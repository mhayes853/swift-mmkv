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

// Operations on a store's files that do not open it, from MMKV::checkExist, MMKV::removeStorage,
// and getStorage in MMKV_IO.cpp, and Android's tryMigrateLegacyMMKVFile in MMKV_Android.cpp.

enum StoreStorage {
  /// Whether both of a store's files exist (`checkExist`).
  static func exists(id: String, rootDirectory: String) -> Bool {
    guard !id.isEmpty, !rootDirectory.isEmpty else { return false }
    return StoreRegistry.withLock {
      let root = StorePaths.normalizedRoot(rootDirectory)
      return StorePaths.resolve(id: id, root: root)?.isComplete == true
    }
  }

  /// Deletes a store's files, under the exclusive file lock so that no other process is using
  /// them (`removeStorage`).
  ///
  /// - Returns: Whether there was anything to delete.
  static func remove(
    id: String,
    rootDirectory: String,
    fileSystem: FileSystem = .live
  ) -> Bool {
    guard !id.isEmpty, !rootDirectory.isEmpty else { return false }
    return StoreRegistry.withLock {
      let root = StorePaths.normalizedRoot(rootDirectory)
      guard let paths = StorePaths.resolve(id: id, root: root) else { return false }
      return Self.removeFiles(paths, fileSystem: fileSystem)
    }
  }

  /// Removes the store with `id` in `directory`, rejecting a store that is open in this process.
  ///
  /// - Returns: Whether the store had files to remove.
  static func remove(id: MMKVStore.ID, in directory: MMKVDirectory) throws(MMKVError) -> Bool {
    guard !id.rawValue.isEmpty, !directory.path.isEmpty else { return false }
    // The registry's lock is held across the check and the removal, so that the store cannot
    // be opened in between.
    return try StoreRegistry.withLock { () throws(MMKVError) in
      let root = StorePaths.normalizedRoot(directory.path)
      let candidates = StorePaths.candidates(id: id.rawValue, root: root)
      if StoreRegistry.instance(atAnyOfDataPaths: candidates.map(\.data)) != nil {
        throw MMKVErrors.storeIsOpen(id: id, directory: directory)
      }
      guard let paths = StorePaths.resolve(id: id.rawValue, root: root) else { return false }
      return Self.removeFiles(paths, fileSystem: .live)
    }
  }

  /// Removes the store whose data file is at `relativePath` in `directory`, for a store whose
  /// identifier is not known.
  ///
  /// - Returns: Whether the store had files to remove.
  static func remove(
    relativePath: String,
    in directory: MMKVDirectory
  ) throws(MMKVError) -> Bool {
    guard !directory.path.isEmpty else { return false }
    return try StoreRegistry.withLock { () throws(MMKVError) in
      let paths = StorePaths(
        relativePath: relativePath,
        root: StorePaths.normalizedRoot(directory.path)
      )
      if let open = StoreRegistry.instance(atAnyOfDataPaths: [paths.data]) {
        throw MMKVErrors.storeIsOpen(id: MMKVStore.ID(rawValue: open.id), directory: directory)
      }
      guard paths.isUnambiguous else { return false }
      return Self.removeFiles(paths, fileSystem: .live)
    }
  }

  /// A lookup error cannot prove the journal is orphaned or that no lock is needed.
  private static func removeFiles(_ paths: StorePaths, fileSystem: FileSystem) -> Bool {
    let hasData = access(paths.data, F_OK) == 0
    guard hasData || errno == ENOENT else { return false }
    let descriptor = fileSystem.open(paths.meta, O_CLOEXEC | O_RDONLY, S_IRWXU)
    if descriptor < 0 {
      guard errno == ENOENT else { return false }
      if hasData && fileSystem.unlink(paths.data) != 0 { return false }
      _ = fileSystem.unlink(paths.journal)
      return hasData
    }
    defer { _ = fileSystem.close(descriptor) }
    let fileLock = FileLock(descriptor: descriptor, fileSystem: fileSystem)
    guard fileLock.lock(.exclusive) else { return false }
    defer { fileLock.unlock(.exclusive) }
    if hasData && fileSystem.unlink(paths.data) != 0 { return false }
    guard fileSystem.unlink(paths.meta) == 0 else { return false }
    _ = fileSystem.unlink(paths.journal)
    return true
  }

  // MARK: - Listing and open stores

  /// The identifier the open store whose data file is at `relativePath` in `directory` was
  /// opened with.
  static func openID(forRelativePath relativePath: String, in directory: MMKVDirectory)
    -> MMKVStore.ID?
  {
    let root = StorePaths.normalizedRoot(directory.path)
    let paths = StorePaths(relativePath: relativePath, root: root)
    return StoreRegistry.instance(atAnyOfDataPaths: [paths.data])
      .map {
        MMKVStore.ID(rawValue: $0.id)
      }
  }

  /// The open store with `id` in normalized `root`.
  static func openStore(id: String, inRoot root: String) -> StoreInstance? {
    StoreRegistry.instance(atAnyOfDataPaths: StorePaths.candidates(id: id, root: root).map(\.data))
  }

  /// Every open store whose files are in normalized `root`.
  static func openStores(inRoot root: String) -> [StoreInstance] {
    StoreRegistry.instances(
      inAnyOfDirectories: [root, StorePaths.hashedDirectory(in: root)]
    )
  }

  // MARK: - File protection

  /// Gives the files of the store with `id` in `root` a data protection class: its two files,
  /// and the journal of a rewrite if one is there.
  ///
  /// - Returns: The files that could not be given the class, and the error number of each.
  static func setProtectionClass(
    _ protectionClass: Int32,
    forID id: String,
    inRoot root: String
  ) -> [(path: String, error: Int32)] {
    StorePaths.candidates(id: id, root: root)
      .flatMap { [$0.data, $0.meta, $0.journal] }
      .filter { FileIdentity(path: $0) != nil }
      .compactMap { path in
        MHKV.setProtectionClass(protectionClass, ofFileAtPath: path).map { (path, $0) }
      }
  }
}
