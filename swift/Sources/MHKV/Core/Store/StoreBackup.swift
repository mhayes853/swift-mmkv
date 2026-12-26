#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import WASILibc
#endif

// A backup is an ordinary store. Capture the source under its own lock, then release it
// before locking the destination, so copies in opposite directions cannot deadlock.

extension StoreStorage {
  // MARK: - Validity

  /// Whether the store with `id` in `directory` exists and its checksum matches its data
  /// (`isFileValid`).
  static func isValid(id: MMKVStore.ID, in directory: MMKVDirectory) -> Bool {
    guard !id.rawValue.isEmpty, !directory.path.isEmpty else { return false }
    let root = StorePaths.normalizedRoot(directory.path)
    guard let paths = StorePaths.resolve(id: id.rawValue, root: root), paths.isComplete else {
      return false
    }
    return StoreSnapshot.read(paths) != nil
  }

  // MARK: - Backing up

  /// Copies the store with `id` in `directory` into `backup`, flushing it first if it is open
  /// (`backupOneToDirectory`).
  ///
  /// - Returns: Whether there was a store to copy.
  static func backUp(
    id: MMKVStore.ID,
    in directory: MMKVDirectory,
    to backup: MMKVDirectory
  ) throws(MMKVError) -> Bool {
    let (root, backupRoot) = try Self.distinctRoots(directory, backup)
    guard !id.rawValue.isEmpty, !directory.path.isEmpty,
      let source = StorePaths.resolve(id: id.rawValue, root: root), source.isComplete
    else { return false }
    if Self.openStore(id: id.rawValue, inRoot: backupRoot) != nil {
      throw MMKVErrors.storeIsOpen(id: id, directory: backup)
    }
    let stores = Self.openStore(id: id.rawValue, inRoot: root).map { [$0] } ?? []
    let didBackUp = try Self.entering(stores) { _ in
      guard !backup.path.isEmpty,
        let destination = StorePaths.resolve(id: id.rawValue, root: backupRoot)
      else { return false }
      return Self.backUp(source, to: destination)
    }
    guard didBackUp else {
      throw MMKVErrors.backupFailed(id: id, directory: directory, backup: backup)
    }
    return true
  }

  /// Copies every store in `directory` into `backup` (`backupAllToDirectory`).
  ///
  /// - Returns: The number of stores copied.
  static func backUpAll(
    in directory: MMKVDirectory,
    to backup: MMKVDirectory
  ) throws(MMKVError) -> Int {
    let (root, backupRoot) = try Self.distinctRoots(directory, backup)
    let openInBackup = Self.openStores(inRoot: backupRoot).map { MMKVStore.ID(rawValue: $0.id) }
      .sorted()
    guard openInBackup.isEmpty else {
      throw MMKVErrors.storesAreOpen(ids: openInBackup, directory: backup)
    }
    let sources = try StorePaths.list(in: directory)
    guard !sources.isEmpty else { return 0 }
    let target = try StorePaths.CopyDestination(root: backupRoot, sources: sources)
    let count = try Self.entering(Self.openStores(inRoot: root)) { _ in
      guard !directory.path.isEmpty, !backup.path.isEmpty else { return 0 }
      return sources.count { source in
        guard let destination = target.paths(for: source) else { return false }
        return Self.backUp(source, to: destination)
      }
    }
    guard count >= sources.count else {
      throw MMKVErrors.storesNotBackedUp(
        count: sources.count - count,
        directory: directory,
        backup: backup
      )
    }
    return count
  }

  private static func backUp(_ source: StorePaths, to destination: StorePaths) -> Bool {
    guard let snapshot = StoreSnapshot.read(source, flushing: true),
      makeDirectories(destination.directory)
    else { return false }
    // Recheck at publication. An instance may have opened since the directory preflight.
    return StoreRegistry.withInstance(atDataPath: destination.data) { _ in
      false
    } closed: {
      snapshot.publish(to: destination)
    }
  }

  // MARK: - Restoring

  /// Overwrites the store with `id` in `directory` with its copy in `backup`, reloads it if it
  /// is open, and tells its listeners (`restoreOneFromDirectory`).
  ///
  /// - Returns: Whether `backup` held a store to copy.
  static func restore(
    id: MMKVStore.ID,
    in directory: MMKVDirectory,
    from backup: MMKVDirectory
  ) throws(MMKVError) -> Bool {
    let (root, backupRoot) = try Self.distinctRoots(directory, backup)
    guard !id.rawValue.isEmpty, !backup.path.isEmpty,
      let source = StorePaths.resolve(id: id.rawValue, root: backupRoot), source.isComplete
    else { return false }
    guard let snapshot = StoreSnapshot.read(source) else {
      throw MMKVErrors.backupInvalid(id: id, backup: backup)
    }
    let openStore = Self.openStore(id: id.rawValue, inRoot: root)
    var restored = [StoreInstance]()
    defer {
      for instance in restored {
        instance.listeners.notifyWholeStore(.restoredFromBackup)
      }
    }
    let didRestore = try Self.entering(openStore.map { [$0] } ?? []) { instances -> Bool in
      guard !directory.path.isEmpty,
        let destination = StorePaths.resolve(id: id.rawValue, root: root),
        Self.restore(snapshot, to: destination)
      else { return false }
      restored = instances
      return true
    }
    guard didRestore else {
      throw MMKVErrors.restoreFailed(id: id, directory: directory, backup: backup)
    }
    return true
  }

  /// Overwrites every store in `directory` that has a copy in `backup`, and tells the listeners
  /// of the open ones (`restoreAllFromDirectory`).
  ///
  /// - Returns: The number of stores overwritten.
  static func restoreAll(
    in directory: MMKVDirectory,
    from backup: MMKVDirectory
  ) throws(MMKVError) -> Int {
    let (root, _) = try Self.distinctRoots(directory, backup)
    let sources = try StorePaths.list(in: backup)
    guard !sources.isEmpty else { return 0 }
    // Include hashed stores in the preflight before overwriting any destination.
    for source in sources {
      guard StoreSnapshot.read(source) != nil else {
        throw MMKVErrors.backupInvalid(id: .init(rawValue: source.relativePath), backup: backup)
      }
    }
    var restored = [StoreInstance]()
    defer {
      for instance in restored {
        instance.listeners.notifyWholeStore(.restoredFromBackup)
      }
    }
    let target = try StorePaths.CopyDestination(root: root, sources: sources)
    let count = try Self.entering(Self.openStores(inRoot: root)) { instances in
      guard !directory.path.isEmpty, !backup.path.isEmpty else { return 0 }
      return sources.count { source in
        guard let destination = target.paths(for: source),
          let snapshot = StoreSnapshot.read(source),
          Self.restore(snapshot, to: destination)
        else { return false }
        if let instance = instances.first(where: { $0.path == destination.data }) {
          restored.append(instance)
        }
        return true
      }
    }
    guard count >= sources.count else {
      throw MMKVErrors.storesNotRestored(
        count: sources.count - count,
        directory: directory,
        backup: backup
      )
    }
    return count
  }

  private static func restore(_ snapshot: StoreSnapshot, to destination: StorePaths) -> Bool {
    guard makeDirectories(destination.directory) else { return false }
    return StoreRegistry.withInstance(atDataPath: destination.data) { instance in
      instance.withState { $0.restore(snapshot) }
    } closed: {
      var state = StoreState(mapping: destination)
      return state.restore(snapshot)
    }
  }

  // MARK: - Support

  /// Normalizes `directory` and `backup`, throwing if they refer to the same directory.
  private static func distinctRoots(
    _ directory: MMKVDirectory,
    _ backup: MMKVDirectory
  ) throws(MMKVError) -> (String, String) {
    let root = StorePaths.normalizedRoot(directory.path)
    let backupRoot = StorePaths.normalizedRoot(backup.path)
    let isSame =
      root == backupRoot
      || FileIdentity(path: root).map { $0 == FileIdentity(path: backupRoot) } ?? false
    if isSame {
      throw MMKVErrors.backupIsStoreDirectory(directory)
    }
    return (root, backupRoot)
  }

  /// Runs `body`, which copies the files of `stores` under their locks, unless one of them is
  /// suspended or closed. None of them is closed until `body` returns.
  ///
  /// The registry's lock is not held meanwhile, because `body` waits for the locks of those
  /// stores, and a thread that holds one of them may be opening another store.
  private static func entering<R>(
    _ stores: [StoreInstance],
    _ body: ([StoreInstance]) -> R
  ) throws(MMKVError) -> R {
    var entered = [StoreGate]()
    defer {
      for gate in entered {
        gate.leaveScope()
      }
    }
    for instance in stores {
      guard instance.gate.enterScope() else { throw MMKVErrors.unavailable(instance) }
      entered.append(instance.gate)
    }
    return body(stores)
  }
}

extension StoreState {
  /// Map an existing path without registering an instance or decoding encrypted records.
  fileprivate init(mapping paths: StorePaths, fileSystem: FileSystem = .live) {
    let configuration = StoreConfiguration(
      id: paths.relativePath,
      rootDirectory: paths.root,
      isMultiProcess: true,
      fileSystem: fileSystem
    )
    self.init(configuration, paths: paths)
  }

  /// A snapshot must never apply the normal discard policy to damaged data.
  fileprivate mutating func recoverSnapshot() -> StoreSnapshot? {
    guard !self.isReadOnly, self.lockProcess(.exclusive) else { return nil }
    defer { self.unlockProcess(.exclusive) }
    self.invalidateLoad()
    defer { self.invalidateLoad() }
    guard self.prepareFilesForLoad() else { return nil }
    return StoreSnapshot(paths: self.paths)
  }
}

// MARK: - Snapshots

/// The bytes and metadata of one validated backup. The checksum covers the stored bytes,
/// so this works for encrypted stores without knowing their key.
struct StoreSnapshot {
  let data: [UInt8]
  let metadata: MetaInfo
  private let metadataBytes: [UInt8]

  /// Use the instance's recursive lock when available, including inside withExclusiveLock.
  /// Valid files need only read access. If the pair is torn, try journal recovery under
  /// the exclusive lock and revalidate the resulting bytes before returning them.
  static func read(_ paths: StorePaths, flushing: Bool = false) -> Self? {
    guard paths.isUnambiguous, paths.isComplete else { return nil }
    return StoreRegistry.withInstance(atDataPath: paths.data) { instance in
      instance.withState { state -> Self? in
        let lock: LockType = flushing ? .exclusive : .shared
        guard state.lockProcess(lock) else { return nil }
        defer { state.unlockProcess(lock) }
        if flushing && !state.needLoadFromFile && !state.sync() { return nil }
        if let snapshot = Self(paths: paths) { return snapshot }
        guard Self.hasMatchingJournal(paths) else { return nil }
        return state.recoverSnapshot()
      }
    } closed: {
      do {
        let fd = open(paths.meta, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let lock = FileLock(descriptor: fd)
        guard lock.lock(.shared) else { return nil }
        defer { lock.unlock(.shared) }
        if let snapshot = Self(paths: paths) { return snapshot }
        guard Self.hasMatchingJournal(paths) else { return nil }
      }
      // Drop the separate shared descriptor before acquiring the mapping's lock.
      var state = StoreState(mapping: paths)
      return state.recoverSnapshot()
    }
  }

  // A leftover journal must never turn an ordinary validation failure into a writable
  // open. Check the sequence before mapping anything. Recovery rechecks it under lock.
  private static func hasMatchingJournal(_ paths: StorePaths) -> Bool {
    guard let header = readHeader(at: paths.journal), let meta = readHeader(at: paths.meta)
    else { return false }
    return header.sequence == meta.sequence
  }

  private static func readHeader(at path: String) -> MetaInfo? {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    return withUnsafeTemporaryAllocation(byteCount: MetaInfo.size, alignment: 8) { bytes in
      guard pread(fd, bytes.baseAddress!, bytes.count, 0) == bytes.count else { return nil }
      return MetaInfo(reading: bytes.baseAddress!)
    }
  }

  init?(paths: StorePaths) {
    guard let meta = readWholeFile(atPath: paths.meta), meta.count >= MetaInfo.size,
      let data = readWholeFile(atPath: paths.data), data.count >= fixed32Size
    else { return nil }
    let metaInfo = meta.withUnsafeBytes { MetaInfo(reading: $0.baseAddress!) }
    let valid = data.withUnsafeBytes { data in
      let actualSize =
        metaInfo.version >= MetaInfo.Version.actualSize
        ? storedSize(metaInfo.actualSize)
        : storedSize(UInt32(littleEndian: data.loadUnaligned(as: UInt32.self)))
      guard actualSize <= data.count - fixed32Size else { return false }
      let contents = UnsafeRawBufferPointer(rebasing: data[fixed32Size..<fixed32Size + actualSize])
      return CRC32.checksum(0, contents) == metaInfo.crcDigest
    }
    guard valid else { return nil }
    self.data = data
    self.metadata = metaInfo
    self.metadataBytes = meta
  }
}

extension StoreState {
  /// Keep both mapped files in place. A peer holding the original metadata descriptor
  /// must observe a new sequence even if the backup came from that same sequence.
  mutating func restore(_ snapshot: StoreSnapshot) -> Bool {
    guard !self.isReadOnly, self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    self.invalidateLoad()
    defer { self.invalidateLoad() }
    guard self.prepareFilesForLoad() else { return false }
    // Prefer a valid confirmed prefix if the last append was interrupted. A damaged
    // destination can still be replaced by an intact backup.
    var valid = false
    var needsRewrite = false
    self.checkDataValid(&valid, &needsRewrite)
    self.actualSize = min(self.actualSize, self.file.size - fixed32Size)
    guard let journal = self.beginRewriteJournal() else { return false }
    if self.file.size < snapshot.data.count {
      guard self.file.truncate(to: snapshot.data.count) else { return false }
    }
    guard let data = self.file.memory, let meta = self.metaFile.memory else { return false }
    snapshot.data.withUnsafeBytes {
      data.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
    }
    self.file.didChange(0..<snapshot.data.count)
    guard self.file.syncToDrive() else { return false }
    var replacement = snapshot.metadata
    replacement.moveToSequence(journal.original.sequence)
    replacement.write(to: meta)
    self.metaFile.didChange(0..<MetaInfo.size)
    self.metaInfo = replacement
    return self.finishRewrite(journal)
  }
}

// MARK: - Publishing backups

extension StoreSnapshot {
  /// Existing backups use the same journal and exclusive metadata lock as restores.
  /// Failure to inspect an existing backup must never send it down the creation path.
  func publish(to paths: StorePaths, fileSystem: FileSystem = .live) -> Bool {
    guard paths.isUnambiguous else { return false }
    if fileSystem.fileSizeAtPath(paths.data) != nil {
      var destination = StoreState(mapping: paths, fileSystem: fileSystem)
      return destination.restore(self)
    }
    guard errno == ENOENT else { return false }
    return self.publishFirstCopy(to: paths, fileSystem: fileSystem)
  }

  /// No previous pair exists to journal. Stage and flush the data, then make the metadata
  /// durable before adding the data name. A metadata-only copy is invisible to listing and
  /// restore and can be retried. Linking refuses to overwrite a concurrent creator's file.
  private func publishFirstCopy(to paths: StorePaths, fileSystem: FileSystem) -> Bool {
    var template = Array("\(paths.data).XXXXXX".utf8CString)
    let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
    guard fd >= 0 else { return false }
    let temporary = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    defer {
      close(fd)
      _ = unlink(temporary)
    }
    guard self.data.withUnsafeBytes({ fileSystem.writeAll(fd, $0) }),
      fileSystem.flushToDrive(fd) == 0
    else { return false }

    let meta = fileSystem.open(paths.meta, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard meta >= 0 else { return false }
    defer { _ = fileSystem.close(meta) }
    let lock = FileLock(descriptor: meta, fileSystem: fileSystem)
    guard lock.lock(.exclusive) else { return false }
    defer { lock.unlock(.exclusive) }
    guard fileSystem.fileSizeAtPath(paths.data) == nil, errno == ENOENT,
      self.metadataBytes.withUnsafeBytes({ fileSystem.writeAll(meta, $0) }),
      fileSystem.flushToDrive(meta) == 0, fileSystem.syncDirectory(paths.directory),
      link(temporary, paths.data) == 0
    else { return false }
    return fileSystem.syncDirectory(paths.directory)
  }
}

/// The contents of the file at `path`, or `nil` if it cannot be read.
private func readWholeFile(atPath path: String) -> [UInt8]? {
  let descriptor = open(path, O_RDONLY | O_CLOEXEC)
  guard descriptor >= 0 else { return nil }
  defer { close(descriptor) }
  var contents = [UInt8]()
  var chunk = [UInt8](repeating: 0, count: 64 * 1_024)
  while true {
    let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress!, $0.count) }
    if count == 0 {
      return contents
    }
    guard count > 0 else {
      if errno == EINTR { continue }
      return nil
    }
    contents.append(contentsOf: chunk[..<count])
  }
}
