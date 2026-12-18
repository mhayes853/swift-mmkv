#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Opens stores, handing back the instance already open for the same files, as MMKV's
/// `getMMKVWithID` does. An instance stays open until it is closed.
enum StoreRegistry {
  private static let lock = ThreadLock()
  nonisolated(unsafe) private static var instances = [String: StoreInstance]()

  /// Opens the store described by `configuration`, creating its files if they do not exist,
  /// or hands back the one already open over those files.
  ///
  /// A store opened with an encryption key is loaded straight away, and is not kept open if its
  /// data cannot be decoded with that key, so that it can be opened again with the right one. A
  /// store opened without a key is loaded when it is first used, as MMKV's are.
  static func open(_ configuration: MMKVConfiguration) throws(MMKVError) -> StoreInstance {
    if let encryption = configuration.encryption, !encryption.isValid {
      throw MMKVErrors.invalidEncryptionKey
    }
    guard !configuration.id.rawValue.isEmpty, !configuration.directory.path.isEmpty else {
      throw MMKVErrors.openFailed(id: configuration.id, directory: configuration.directory)
    }
    let root = StorePaths.normalizedRoot(configuration.directory.path)
    if !configuration.isReadOnly {
      makeDirectories(root)
    }
    let instance = try Self.lock.withLock { () throws(MMKVError) -> StoreInstance in
      let key = StorePaths.instanceKey(id: configuration.id.rawValue, root: root)
      if let instance = Self.instances[key] {
        if instance.hasUndecodableData {
          throw MMKVErrors.wrongEncryptionKey(
            id: configuration.id,
            directory: configuration.directory
          )
        }
        return instance
      }
      if !configuration.isReadOnly {
        let special = "\(root)/\(StorePaths.specialCharacterDirectoryName)"
        if access(special, F_OK) != 0 {
          makeDirectories(special)
        }
      }
      var storeConfiguration = StoreConfiguration(configuration)
      #if os(Android)
        // An older MMKV on Android named a store's files after a hash of their path. They are
        // renamed when possible, and used under the old name when not.
        if StoreStorage.tryMigrateLegacyFiles(id: storeConfiguration.id, root: root)
          == .oldToNewMigrateFail
        {
          storeConfiguration.id = StoreStorage.legacyID(id: storeConfiguration.id, root: root)
        }
      #endif
      Log.info("prepare to load \(storeConfiguration.id) (id \(key)) from rootPath \(root)")
      let instance = StoreInstance(storeConfiguration, root: root, id: configuration.id.rawValue)
      if storeConfiguration.encryptionKey?.isEmpty == false,
        instance.loadAndCheckForWrongEncryptionKey()
      {
        throw MMKVErrors.wrongEncryptionKey(
          id: configuration.id,
          directory: configuration.directory
        )
      }
      Self.instances[key] = instance
      return instance
    }
    if !configuration.isReadOnly, let protectionClass = configuration.fileProtection.cValue {
      let failures = StoreStorage.setProtectionClass(
        protectionClass,
        forID: configuration.id.rawValue,
        inRoot: root
      )
      for (path, error) in failures {
        Log.warning("failed to set the file protection of [\(path)], errno \(error)")
      }
    }
    return instance
  }
}

extension StoreConfiguration {
  fileprivate init(_ configuration: MMKVConfiguration) {
    self.init(
      id: configuration.id.rawValue,
      rootDirectory: configuration.directory.path,
      isMultiProcess: configuration.mode == .multiProcess,
      isReadOnly: configuration.isReadOnly,
      expectedCapacity: max(configuration.expectedCapacity, 0),
      recoverOnError: configuration.recovery == .recover,
      compareBeforeSet: configuration.compareBeforeSet,
      itemSizeLimit: UInt32(clamping: configuration.itemSizeLimit ?? 0),
      encryptionKey: configuration.encryption?.key,
      isAES256: configuration.encryption?.isAES256 ?? false,
      externalChanges: configuration.externalChanges
    )
  }
}

extension MMKVConfiguration.FileProtection {
  /// The number Darwin gives the class, or `nil` to leave a file's class alone.
  fileprivate var cValue: Int32? {
    switch self {
    case .completeUntilFirstUserAuthentication: 3
    case .none: 4
    case .unchanged: nil
    }
  }
}

extension StoreRegistry {
  /// Runs `body` holding the lock that guards the registry (`g_instanceLock`).
  static func withLock<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
    try Self.lock.withLock(body)
  }

  /// Forgets `instance`, so that the next open of its files makes a new one, and unmaps and
  /// closes its files (`close`). The caller must make sure that nothing else is using the
  /// instance, or will.
  static func close(_ instance: StoreInstance) {
    Self.lock.withLock {
      if let key = Self.instances.first(where: { $0.value === instance })?.key {
        Self.instances[key] = nil
      }
    }
    instance.releaseFiles()
  }

  /// Runs `open` with the open instance whose data file is at `dataPath`, however that path is
  /// spelled, or `closed` if no instance has the file open.
  ///
  /// `closed` runs with the registry locked, so that no instance is made over the file meanwhile.
  /// `open` runs without it, because it waits for the instance's lock, and a thread that holds
  /// that lock may be opening another store.
  static func withInstance<R>(
    atDataPath dataPath: String,
    open: (StoreInstance) -> R,
    closed: () -> R
  ) -> R {
    Self.lock.lock()
    guard let instance = Self.instance(atAnyOfDataPaths: [dataPath]) else {
      defer { Self.lock.unlock() }
      return closed()
    }
    Self.lock.unlock()
    return open(instance)
  }

  /// The open instance that has one of `dataPaths` as its data file, however that file's path
  /// is spelled.
  static func instance(atAnyOfDataPaths dataPaths: [String]) -> StoreInstance? {
    func files(_ dataPath: String) -> [FileIdentity] {
      [dataPath, StorePaths.metaPath(dataPath: dataPath)].compactMap(FileIdentity.init(path:))
    }
    return Self.lock.withLock {
      let targets = Set(dataPaths.flatMap(files))
      return Self.instances.values.first {
        dataPaths.contains($0.path) || files($0.path).contains(where: targets.contains)
      }
    }
  }

  /// Every open instance whose data file is in one of `directories`, however their paths are
  /// spelled.
  static func instances(inAnyOfDirectories directories: [String]) -> [StoreInstance] {
    Self.lock.withLock {
      let identities = Set(directories.compactMap(FileIdentity.init(path:)))
      return Self.instances.values.filter { instance in
        let path = instance.path
        let directory = String(path[..<(path.lastIndex(of: "/") ?? path.startIndex)])
        return directories.contains(directory)
          || FileIdentity(path: directory).map(identities.contains) ?? false
      }
    }
  }
}

/// Creates a directory and any missing parents, as MMKV's `mkPath` does.
@discardableResult
func makeDirectories(_ path: String) -> Bool {
  var current = ""
  let components = path.split(separator: "/", omittingEmptySubsequences: false)
  for (index, component) in components.enumerated() {
    current += (index == 0 ? "" : "/") + component
    guard !current.isEmpty else { continue }
    var status = stat()
    if stat(current, &status) != 0 {
      if errno != ENOENT || mkdir(current, 0o777) != 0 {
        if index == components.count - 1 {
          return false
        }
      }
    } else if (status.st_mode & S_IFMT) != S_IFDIR {
      return false
    }
  }
  return true
}
