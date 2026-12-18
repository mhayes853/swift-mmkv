#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

// Operations on a store's files that do not open it, from MMKV::checkExist, MMKV::removeStorage,
// and getStorage in MMKV_IO.cpp, and Android's tryMigrateLegacyMMKVFile in MMKV_Android.cpp.

enum StoreStorage {
  /// Whether both of a store's files exist (`checkExist`).
  static func exists(id: String, rootDirectory: String) -> Bool {
    guard !id.isEmpty, !rootDirectory.isEmpty else { return false }
    return StoreRegistry.withLock {
      guard let paths = Self.paths(id: id, root: StorePaths.normalizedRoot(rootDirectory)) else {
        return false
      }
      return paths.data != nil && paths.meta != nil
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
      guard let paths = Self.paths(id: id, root: StorePaths.normalizedRoot(rootDirectory)),
        paths.data != nil || paths.meta != nil
      else {
        return false
      }
      Self.removeFiles(dataPath: paths.data, metaPath: paths.meta, fileSystem: fileSystem)
      return true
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
      let dataPaths = Self.dataPaths(forID: id.rawValue, root: root)
      if StoreRegistry.instance(atAnyOfDataPaths: dataPaths) != nil {
        throw MMKVErrors.storeIsOpen(id: id, directory: directory)
      }
      let didRemove = Self.remove(id: id.rawValue, rootDirectory: directory.path)
      // Clean up any stray journal left behind without a data file.
      for dataPath in dataPaths {
        _ = unlink(StorePaths.journalPath(dataPath: dataPath))
      }
      return didRemove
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
      let dataPath = "\(StorePaths.normalizedRoot(directory.path))/\(relativePath)"
      let metaPath = StorePaths.metaPath(dataPath: dataPath)
      if let open = StoreRegistry.instance(atAnyOfDataPaths: [dataPath]) {
        throw MMKVErrors.storeIsOpen(id: MMKVStore.ID(rawValue: open.id), directory: directory)
      }
      let hasData = FileIdentity(path: dataPath) != nil
      let hasMeta = FileIdentity(path: metaPath) != nil
      guard hasData || hasMeta else { return false }
      Self.removeFiles(
        dataPath: hasData ? dataPath : nil,
        metaPath: hasMeta ? metaPath : nil,
        fileSystem: .live
      )
      _ = unlink(StorePaths.journalPath(dataPath: dataPath))
      return true
    }
  }

  /// Deletes the given data, metadata, and journal files, holding the exclusive lock on the
  /// metadata file when it exists so any write in progress finishes first.
  private static func removeFiles(
    dataPath: String?,
    metaPath: String?,
    fileSystem: FileSystem
  ) {
    defer {
      if let dataPath {
        _ = fileSystem.unlink(StorePaths.journalPath(dataPath: dataPath))
      }
    }
    guard let metaPath else {
      if let dataPath {
        _ = fileSystem.unlink(dataPath)
      }
      return
    }
    let descriptor = fileSystem.open(metaPath, O_CLOEXEC | O_RDONLY, S_IRWXU)
    guard descriptor >= 0 else {
      if let dataPath {
        _ = fileSystem.unlink(dataPath)
      }
      return
    }
    defer { _ = fileSystem.close(descriptor) }
    let fileLock = FileLock(descriptor: descriptor, fileSystem: fileSystem)
    fileLock.lock(.exclusive)
    if let dataPath {
      _ = fileSystem.unlink(dataPath)
    }
    _ = fileSystem.unlink(metaPath)
    fileLock.unlock(.exclusive)
  }

  // MARK: - Listing and open stores

  /// The path of every store's data file relative to `directory`, in no particular order.
  static func relativePaths(in directory: MMKVDirectory) throws(MMKVError) -> [String] {
    let hashedDirectory = "\(directory.path)/\(StorePaths.specialCharacterDirectoryName)"
    guard
      let names = Self.storeNames(in: directory.path),
      let hashedNames = Self.storeNames(in: hashedDirectory)
    else {
      throw MMKVErrors.directoryUnreadable(directory)
    }
    return names + hashedNames.map { "\(StorePaths.specialCharacterDirectoryName)/\($0)" }
  }

  /// The names in `directory` that are a regular file with a regular `.crc` file beside them,
  /// or `nil` if the directory exists but cannot be read.
  static func storeNames(in directory: String) -> [String]? {
    guard let names = fileNames(inDirectoryAtPath: directory) else { return nil }
    let regular = Set(names.filter { isRegularFile(atPath: "\(directory)/\($0)") })
    return names.filter {
      regular.contains($0) && regular.contains(StorePaths.metaPath(dataPath: $0))
    }
  }

  /// The identifier the open store whose data file is at `relativePath` in `directory` was
  /// opened with.
  static func openID(forRelativePath relativePath: String, in directory: MMKVDirectory)
    -> MMKVStore.ID?
  {
    let dataPath = "\(StorePaths.normalizedRoot(directory.path))/\(relativePath)"
    return StoreRegistry.instance(atAnyOfDataPaths: [dataPath]).map {
      MMKVStore.ID(rawValue: $0.id)
    }
  }

  /// The paths the data file of the store with `id` may have inside normalized `root`.
  static func dataPaths(forID id: String, root: String) -> [String] {
    var paths = [StorePaths.dataPath(id: id, root: root)]
    #if os(Android)
      // An older MMKV on Android named a store's files after a hash of their path. Opening
      // such a store moves it to its proper name when it can, and goes on using the old name
      // when it cannot.
      paths.append("\(root)/\(Self.legacyID(id: id, root: root))")
    #endif
    return paths
  }

  /// The open store with `id` in normalized `root`.
  static func openStore(id: String, inRoot root: String) -> StoreInstance? {
    StoreRegistry.instance(atAnyOfDataPaths: Self.dataPaths(forID: id, root: root))
  }

  /// Every open store whose files are in normalized `root`.
  static func openStores(inRoot root: String) -> [StoreInstance] {
    StoreRegistry.instances(
      inAnyOfDirectories: [root, "\(root)/\(StorePaths.specialCharacterDirectoryName)"]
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
    Self.dataPaths(forID: id, root: root)
      .flatMap { [$0, StorePaths.metaPath(dataPath: $0), StorePaths.journalPath(dataPath: $0)] }
      .filter { FileIdentity(path: $0) != nil }
      .compactMap { path in
        SwiftMMKV.setProtectionClass(protectionClass, ofFileAtPath: path).map { (path, $0) }
      }
  }

  // MARK: - Paths and Android legacy migration

  /// The paths of a store's files that exist, or `nil` on Android when neither the store nor its
  /// legacy files exist (`getStorage`).
  static func paths(id: String, root: String) -> (data: String?, meta: String?)? {
    var realID = id
    #if os(Android)
      switch tryMigrateLegacyFiles(id: id, root: root) {
      case .noneExist: return nil
      case .oldToNewMigrateFail: realID = legacyID(id: id, root: root)
      default: break
      }
    #endif
    let dataPath = StorePaths.dataPath(id: realID, root: root)
    let metaPath = StorePaths.metaPath(dataPath: dataPath)
    return (
      access(dataPath, F_OK) == 0 ? dataPath : nil,
      access(metaPath, F_OK) == 0 ? metaPath : nil
    )
  }

  /// The identifier an older MMKV on Android used for a store in a directory other than the
  /// default one: the MD5 of its path (`legacyMmapedKVKey`).
  static func legacyID(id: String, root: String) -> String {
    StorePaths.instanceKey(id: id, root: root)
  }

  enum MigrateStatus {
    case notSpecial, noneExist, newExist, oldToNewMigrated, oldToNewMigrateFail, oldAndNewExist
  }

  /// Renames a store's files from the name an older MMKV on Android gave them, if they exist and
  /// the new ones do not (`tryMigrateLegacyMMKVFile`).
  ///
  /// The C++ core checks that no other process has the old files open with an exclusive lock on
  /// bytes 2 to 4 of the data file, although open stores hold their migration lock on the
  /// metadata file. This does the same.
  static func tryMigrateLegacyFiles(id: String, root: String) -> MigrateStatus {
    let legacy = Self.legacyID(id: id, root: root)
    if legacy == id {
      return .notSpecial
    }
    let path = StorePaths.dataPath(id: legacy, root: root)
    let targetPath = StorePaths.dataPath(id: id, root: root)
    let oldExists = access(path, F_OK) == 0
    let newExists = access(targetPath, F_OK) == 0
    guard oldExists else {
      return newExists ? .newExist : .noneExist
    }
    if newExists {
      Log.warning("both legacy file [\(path)] and new file [\(targetPath)] exist")
      return .oldAndNewExist
    }
    #if os(Linux) || os(Android)
      let descriptor = open(path, O_CLOEXEC | O_RDWR)
      if descriptor >= 0 {
        defer { close(descriptor) }
        let migrationLock = FileLock(
          descriptor: descriptor,
          kind: .openFileDescription(start: 2, length: 3)
        )
        if migrationLock.tryLock(.exclusive).locked {
          defer { migrationLock.unlock(.exclusive) }
          if rename(path, targetPath) == 0
            && rename(
              StorePaths.metaPath(dataPath: path),
              StorePaths.metaPath(dataPath: targetPath)
            )
              == 0
          {
            return .oldToNewMigrated
          }
        }
      }
    #endif
    return .oldToNewMigrateFail
  }
}
