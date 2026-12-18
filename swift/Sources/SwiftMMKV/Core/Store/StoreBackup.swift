#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

// Copying stores to and from a backup directory, from MMKV's backupOneToDirectory,
// backupAllToDirectory, restoreOneFromDirectory, and restoreAllFromDirectory in MMKV.cpp, its
// static isFileValid in MMKV_IO.cpp, and copyFile and copyFileContent in MemoryFile.cpp.
//
// A backup is a copy of a store's two files under the same names, taken with the store's file
// lock held, so a backup directory is itself a directory of stores.

extension StoreStorage {
  // MARK: - Validity

  /// Whether the store with `id` in `directory` exists and its checksum matches its data
  /// (`isFileValid`).
  static func isValid(id: MMKVStore.ID, in directory: MMKVDirectory) -> Bool {
    guard !id.rawValue.isEmpty, !directory.path.isEmpty else { return false }
    return StoreRegistry.withLock {
      let root = StorePaths.normalizedRoot(directory.path)
      guard let paths = Self.paths(id: id.rawValue, root: root),
        let dataPath = paths.data,
        let metaPath = paths.meta,
        let meta = readWholeFile(atPath: metaPath), meta.count >= MetaInfo.size,
        let data = readWholeFile(atPath: dataPath), data.count >= fixed32Size
      else {
        return false
      }
      let metaInfo = meta.withUnsafeBytes { MetaInfo(reading: $0.baseAddress!) }
      return data.withUnsafeBytes { data in
        let actualSize =
          metaInfo.version >= MetaInfo.Version.actualSize
          ? Int(metaInfo.actualSize)
          : Int(UInt32(littleEndian: data.loadUnaligned(as: UInt32.self)))
        guard actualSize <= data.count - fixed32Size else { return false }
        let contents = UnsafeRawBufferPointer(rebasing: data[fixed32Size..<fixed32Size + actualSize])
        return CRC32.checksum(0, contents) == metaInfo.crcDigest
      }
    }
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
    guard Self.exists(id: id.rawValue, rootDirectory: directory.path) else { return false }
    if Self.openStore(id: id.rawValue, inRoot: backupRoot) != nil {
      throw MMKVErrors.storeIsOpen(id: id, directory: backup)
    }
    let didBackUp = try Self.entering(Self.openStore(id: id.rawValue, inRoot: root).map { [$0] } ?? [])
    { _ -> Bool in
      guard !id.rawValue.isEmpty, !directory.path.isEmpty, !backup.path.isEmpty,
        let sourcePath = Self.existingDataPath(id: id.rawValue, root: root)
      else {
        Log.warning("file with ID [\(id.rawValue)] not exist in path [\(root)]")
        return false
      }
      return Self.backUp(dataPath: sourcePath, to: Self.makeDataPath(id: id.rawValue, root: backupRoot))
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
    let storeCount = try Self.relativePaths(in: directory).count
    guard storeCount > 0 else { return 0 }
    let count = try Self.entering(Self.openStores(inRoot: root)) { _ in
      guard !directory.path.isEmpty, !backup.path.isEmpty else { return 0 }
      return Self.forEachStore(in: root, copiedTo: backupRoot, Self.backUp(dataPath:to:))
    }
    guard count >= storeCount else {
      throw MMKVErrors.storesNotBackedUp(
        count: storeCount - count,
        directory: directory,
        backup: backup
      )
    }
    return count
  }

  private static func backUp(dataPath: String, to destination: String) -> Bool {
    Log.info("backup one mmkv from [\(dataPath)] to [\(destination)]")
    return StoreRegistry.withInstance(atDataPath: dataPath) { instance in
      instance.backUp(to: destination)
    } closed: {
      let metaPath = StorePaths.metaPath(dataPath: dataPath)
      let descriptor = open(metaPath, O_RDONLY | O_CLOEXEC)
      guard descriptor >= 0 else { return false }
      defer { close(descriptor) }
      // Every opener of the store locks its metadata file to write.
      let fileLock = FileLock(descriptor: descriptor)
      fileLock.lock(.shared)
      defer { fileLock.unlock(.shared) }
      return copyStoreFiles(dataPath: dataPath, metaPath: metaPath, to: destination)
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
    guard Self.exists(id: id.rawValue, rootDirectory: backup.path) else { return false }
    guard Self.isValid(id: id, in: backup) else {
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
      restored = instances
      guard !id.rawValue.isEmpty, !directory.path.isEmpty, !backup.path.isEmpty else { return false }
      makeDirectories(root)
      var destination = Self.makeDataPath(id: id.rawValue, root: root)
      #if os(Android)
        if Self.tryMigrateLegacyFiles(id: id.rawValue, root: root) == .oldToNewMigrateFail {
          destination = StorePaths.dataPath(id: Self.legacyID(id: id.rawValue, root: root), root: root)
        }
      #endif
      return Self.restore(
        dataPath: StorePaths.dataPath(id: id.rawValue, root: backupRoot),
        to: destination
      )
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
    let (root, backupRoot) = try Self.distinctRoots(directory, backup)
    let relativePaths = try Self.relativePaths(in: backup)
    guard !relativePaths.isEmpty else { return 0 }
    // A store whose identifier its files do not tell cannot be asked about.
    for path in relativePaths where !path.contains("/") {
      let id = MMKVStore.ID(rawValue: path)
      guard Self.isValid(id: id, in: backup) else {
        throw MMKVErrors.backupInvalid(id: id, backup: backup)
      }
    }
    var restored = [StoreInstance]()
    defer {
      for instance in restored {
        instance.listeners.notifyWholeStore(.restoredFromBackup)
      }
    }
    let count = try Self.entering(Self.openStores(inRoot: root)) { instances in
      restored = instances
      guard !directory.path.isEmpty, !backup.path.isEmpty else { return 0 }
      return Self.forEachStore(in: backupRoot, copiedTo: root, Self.restore(dataPath:to:))
    }
    guard count >= relativePaths.count else {
      throw MMKVErrors.storesNotRestored(
        count: relativePaths.count - count,
        directory: directory,
        backup: backup
      )
    }
    return count
  }

  private static func restore(dataPath source: String, to destination: String) -> Bool {
    let sourceMetaPath = StorePaths.metaPath(dataPath: source)
    // What a restore needs of its source (`isValidRestoreSource`).
    guard let dataSize = FileSystem.live.fileSizeAtPath(source), dataSize >= fixed32Size,
      let meta = readWholeFile(atPath: sourceMetaPath), meta.count >= MetaInfo.size
    else {
      return false
    }
    Log.info("restore one mmkv from [\(source)] to [\(destination)]")
    return StoreRegistry.withInstance(atDataPath: destination) { instance in
      instance.restore(fromDataPath: source, meta: meta)
    } closed: {
      let metaPath = StorePaths.metaPath(dataPath: destination)
      let descriptor = open(metaPath, O_RDWR | O_CREAT | O_CLOEXEC, S_IRWXU)
      guard descriptor >= 0 else { return false }
      defer { close(descriptor) }
      let fileLock = FileLock(descriptor: descriptor)
      fileLock.lock(.exclusive)
      defer { fileLock.unlock(.exclusive) }
      // The journal of a rewrite the old data never finished says nothing about the new data.
      _ = unlink(StorePaths.journalPath(dataPath: destination))
      let dataDescriptor = open(destination, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, S_IRWXU)
      guard dataDescriptor >= 0 else { return false }
      defer { close(dataDescriptor) }
      return copyContents(ofFileAtPath: source, to: dataDescriptor, truncating: false)
        && copyContents(ofFileAtPath: sourceMetaPath, to: descriptor, truncating: true)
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

  /// The path of the data file of the store with this identifier, if it has one, which on
  /// Android may be under the name an older MMKV gave it.
  private static func existingDataPath(id: String, root: String) -> String? {
    #if os(Android)
      switch Self.tryMigrateLegacyFiles(id: id, root: root) {
      case .noneExist: return nil
      case .oldToNewMigrateFail:
        return StorePaths.dataPath(id: Self.legacyID(id: id, root: root), root: root)
      default: break
      }
    #endif
    return StorePaths.dataPath(id: id, root: root)
  }

  /// The path the data file of the store with this identifier has in `root`, after making the
  /// directories it is in.
  private static func makeDataPath(id: String, root: String) -> String {
    let relative = StorePaths.relativeDataPath(id: id)
    makeDirectories(
      relative.isSpecial ? "\(root)/\(StorePaths.specialCharacterDirectoryName)" : root
    )
    return "\(root)/\(relative.path)"
  }

  /// Calls `copy` with the data file of every store in `source`, and of every store whose
  /// identifier is not a file name, and where that file goes in `destination`.
  ///
  /// - Returns: The number of stores `copy` returned `true` for.
  private static func forEachStore(
    in source: String,
    copiedTo destination: String,
    _ copy: (_ dataPath: String, _ destination: String) -> Bool
  ) -> Int {
    var count = 0
    for directory in ["", "/\(StorePaths.specialCharacterDirectoryName)"] {
      let (sourceDirectory, destinationDirectory) = (source + directory, destination + directory)
      guard let stores = Self.storeNames(in: sourceDirectory), !stores.isEmpty else { continue }
      makeDirectories(destinationDirectory)
      for name in stores
      where copy("\(sourceDirectory)/\(name)", "\(destinationDirectory)/\(name)") {
        count += 1
      }
    }
    return count
  }
}

// MARK: - Open stores

extension StoreInstance {
  /// Copies this store's files to `destination` and the metadata file beside it, with the store
  /// flushed and its shared file lock held.
  fileprivate func backUp(to destination: String) -> Bool {
    self.withState { state in
      state.lockProcess(.shared)
      defer { state.unlockProcess(.shared) }
      state.sync()
      return copyStoreFiles(dataPath: state.path, metaPath: state.crcPath, to: destination)
    }
  }

  /// Overwrites this store's files with the data file at `source` and the metadata `meta`, with
  /// its exclusive file lock held, and has the next operation load them.
  fileprivate func restore(fromDataPath source: String, meta: [UInt8]) -> Bool {
    self.withState { state in
      state.lockProcess(.exclusive)
      defer { state.unlockProcess(.exclusive) }
      guard !state.isReadOnly, state.metaFile.isFileValid, let metaMemory = state.metaFile.memory
      else {
        return false
      }
      state.sync()
      // The journal of a rewrite the old data never finished says nothing about the new data.
      state.closeRewriteJournal()
      _ = state.fileSystem.unlink(state.journalPath)
      let didCopy = copyContents(
        ofFileAtPath: source,
        to: state.file.fileDescriptor,
        truncating: true
      )
      state.file.cleanMayflyFD()
      if didCopy {
        meta.withUnsafeBytes { metaMemory.copyMemory(from: $0.baseAddress!, byteCount: MetaInfo.size) }
      }
      state.clearMemoryCache()
      // An instance that has not loaded yet skips that, but may have mapped the file, whose size
      // has changed.
      state.file.clearMemoryCache()
      return didCopy
    }
  }
}

// MARK: - Copying files

/// Copies a store's two files to `destination` and the metadata file beside it.
private func copyStoreFiles(dataPath: String, metaPath: String, to destination: String) -> Bool {
  // A journal left beside an earlier copy says nothing about this one, and a load would take it
  // for the journal of a rewrite that never finished.
  _ = unlink(StorePaths.journalPath(dataPath: destination))
  return copyFile(atPath: dataPath, to: destination)
    && copyFile(atPath: metaPath, to: StorePaths.metaPath(dataPath: destination))
}

/// Copies the file at `source` to `destination`, which only ever holds the whole of an earlier
/// copy or of this one (`copyFile`).
///
/// The copy is made beside `destination` and renamed over it. MMKV makes it in the temporary
/// directory instead, and when that is on another volume, where a rename fails, copies it a
/// second time, over the destination in place.
private func copyFile(atPath source: String, to destination: String) -> Bool {
  var template = Array("\(destination).XXXXXX".utf8CString)
  let descriptor = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
  guard descriptor >= 0 else {
    Log.error("fail to create a temporary file beside [\(destination)], errno: \(errno)")
    return false
  }
  let temporaryPath = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
  let didCopy = copyContents(ofFileAtPath: source, to: descriptor, truncating: false)
  close(descriptor)
  guard didCopy, rename(temporaryPath, destination) == 0 else {
    if didCopy {
      Log.error("fail to rename [\(temporaryPath)] to [\(destination)], errno: \(errno)")
    }
    _ = unlink(temporaryPath)
    return false
  }
  return true
}

/// Writes the contents of the file at `source` to `descriptor`, from its start
/// (`copyFileContent`).
///
/// - Parameter truncating: Whether to cut the file off where the contents end, for a file that
///   may have been longer.
private func copyContents(
  ofFileAtPath source: String,
  to descriptor: Int32,
  truncating: Bool
) -> Bool {
  guard descriptor >= 0 else { return false }
  let sourceDescriptor = open(source, O_RDONLY | O_CLOEXEC)
  guard sourceDescriptor >= 0 else { return false }
  defer { close(sourceDescriptor) }
  guard lseek(descriptor, 0, SEEK_SET) >= 0 else { return false }
  var total = 0
  let didCopy = withUnsafeTemporaryAllocation(byteCount: 64 * 1_024, alignment: 16) { buffer in
    while true {
      let count = read(sourceDescriptor, buffer.baseAddress!, buffer.count)
      if count == 0 {
        return true
      }
      guard count > 0 else {
        if errno == EINTR { continue }
        Log.error("fail to read file [\(source)], errno: \(errno)")
        return false
      }
      var written = 0
      while written < count {
        let result = write(descriptor, buffer.baseAddress! + written, count - written)
        guard result > 0 else {
          if result < 0 && errno == EINTR { continue }
          Log.error("fail to write a copy of [\(source)], errno: \(errno)")
          return false
        }
        written += result
      }
      total += count
    }
  }
  guard didCopy else { return false }
  if truncating && ftruncate(descriptor, off_t(total)) != 0 {
    Log.error("fail to truncate a copy of [\(source)] to \(total), errno: \(errno)")
    return false
  }
  return true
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
