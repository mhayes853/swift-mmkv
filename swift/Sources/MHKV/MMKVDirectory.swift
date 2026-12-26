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

/// A directory that holds MMKV stores.
///
/// A directory is only a path. Creating one touches nothing on disk, and two directories with
/// the same path are the same directory.
///
/// ```swift
/// let directory = MMKVDirectory(path: "/path/to/app/files/mmkv")
/// let store = try MMKVStore(MMKVConfiguration(directory: directory, mode: .singleProcess))
/// ```
public struct MMKVDirectory: Sendable, Hashable {
  /// The directory's path.
  public var path: String

  /// Creates a directory from its path.
  public init(path: String) {
    self.path = path
  }
}

extension MMKVDirectory {
  /// The directory react-native-mmkv keeps its stores in on Android when its `path` option is
  /// not set, which is the `mmkv` directory inside the app's files directory.
  ///
  /// - Parameter filesDirectory: The path of the app's `Context.getFilesDir()`.
  public static func reactNative(filesDirectory: String) -> MMKVDirectory {
    let separator = filesDirectory.hasSuffix("/") ? "" : "/"
    return MMKVDirectory(path: filesDirectory + separator + "mmkv")
  }
}

// MARK: - Temporary Directories

extension MMKVDirectory {
  /// A new directory inside the system's temporary directory, for stores that do not need to
  /// last, such as those of tests and previews.
  ///
  /// ```swift
  /// let directory = MMKVDirectory.temporary()
  /// let store = try MMKVStore(MMKVConfiguration(directory: directory, mode: .singleProcess))
  /// ```
  ///
  /// Every call returns a different directory, so the stores in it start empty. Like any
  /// directory this is only a path, and nothing is created until a store is opened in it.
  ///
  /// Nothing removes the directory, and its stores are stores like any other. They last
  /// until the system clears its temporary directory, which it may do whenever the process is
  /// not running.
  ///
  /// The system's temporary directory is the `TMPDIR` environment variable. Where that is not
  /// set it is `/tmp`, or `/data/local/tmp` on Android, which an app cannot write to. Recent
  /// versions of Android set `TMPDIR` to the app's cache directory. On one that does not,
  /// opening a store here throws ``MMKVError/Code/openFailed``, so either set
  /// `TMPDIR` when the app launches or make a directory in the app's cache directory with
  /// ``init(path:)``.
  public static func temporary() -> MMKVDirectory {
    MMKVDirectory(
      path: temporaryDirectory() + "mhkv-"
        + String(UInt64.random(in: .min ... .max), radix: 16)
    )
  }
}

/// The directory for temporary files, ending in a slash.
private func temporaryDirectory() -> String {
  #if os(Android)
    let fallback = "/data/local/tmp"
  #else
    let fallback = "/tmp"
  #endif
  let directory = getenv("TMPDIR").map { String(cString: $0) } ?? fallback
  return directory.hasSuffix("/") ? directory : directory + "/"
}

// MARK: - Stores

extension MMKVDirectory {
  /// Whether the directory holds a store with this identifier.
  ///
  /// A store counts as present when both of its files exist, which they do once the store has
  /// been opened. This does not open the store or create anything.
  public func containsStore(id: MMKVStore.ID = .default) -> Bool {
    StoreStorage.exists(id: id.rawValue, rootDirectory: self.path)
  }

  /// Deletes the files of the store with this identifier.
  ///
  /// The store's file lock is held while its files are deleted, so this waits for another
  /// process that is in the middle of a write. A process that still has the store open keeps
  /// working on the deleted files, and what it writes afterwards is lost.
  ///
  /// A store that is open in this process cannot be removed, and a store stays open for the
  /// rest of the process once an ``MMKVStore`` has been created for it. Remove a store before
  /// opening it, or empty an open one with ``MMKVStore/removeAll(keepingCapacity:)``.
  ///
  /// - Returns: Whether the store had files to delete.
  /// - Throws: ``MMKVError/Code/storeIsOpen`` if the store is open in this process.
  @discardableResult
  public func removeStore(id: MMKVStore.ID = .default) throws(MMKVError) -> Bool {
    try StoreStorage.remove(id: id, in: self)
  }
}

// MARK: - Listing

extension MMKVDirectory {
  /// A store found in a directory.
  public struct StoreEntry: Sendable, Hashable {
    /// The store's identifier, or `nil` when it cannot be told from the store's files.
    ///
    /// A store's files are named after its identifier. An identifier that cannot be a file
    /// name, because it contains one of `\ / : * ? " < > |`, is replaced by a hash of itself,
    /// which cannot be turned back into the identifier. New identifiers ending in `.crc`
    /// or `.journal` also use this layout to protect the files of other stores.
    public let id: MMKVStore.ID?

    /// The path of the store's data file relative to the directory.
    public let relativePath: String

    fileprivate init(paths: StorePaths) {
      self.relativePath = paths.relativePath
      self.id = paths.isHashed ? nil : MMKVStore.ID(rawValue: paths.relativePath)
    }

    /// Whether this is the store with the given identifier. This can be answered for a store
    /// whose ``id`` is `nil` too, because the identifier's hash can be compared.
    public func isStore(id: MMKVStore.ID) -> Bool {
      self.id == id || StorePaths.relativeDataPath(id: id.rawValue).path == self.relativePath
    }
  }

  /// Every store in the directory, ordered by ``StoreEntry/relativePath``.
  ///
  /// A store is listed when both of its files exist, which is the test
  /// ``containsStore(id:)`` uses. Listing opens no store. Any other file that has a file of the
  /// same name ending in `.crc` beside it is listed too, which matters when the directory holds
  /// more than stores, as an app group's container does.
  ///
  /// A directory that does not exist has no stores.
  ///
  /// - Throws: ``MMKVError/Code/directoryUnreadable`` if the directory exists but cannot be
  ///   read.
  public var stores: [StoreEntry] {
    get throws(MMKVError) {
      try StorePaths.list(in: self).sorted { $0.relativePath < $1.relativePath }.map(StoreEntry.init)
    }
  }

  /// Deletes the files of a store found by ``stores``, as ``removeStore(id:)`` does.
  ///
  /// - Returns: Whether the store had files to delete.
  /// - Throws: ``MMKVError/Code/storeIsOpen`` if the store is open in this process.
  @discardableResult
  public func removeStore(_ entry: StoreEntry) throws(MMKVError) -> Bool {
    guard let id = entry.id else {
      return try StoreStorage.remove(relativePath: entry.relativePath, in: self)
    }
    return try StoreStorage.remove(id: id, in: self)
  }

  /// Deletes the files of every store in the directory, including those ``stores`` cannot name.
  ///
  /// Stores that are open in this process are left alone, and reported once every other store
  /// has been removed.
  ///
  /// - Returns: The number of stores removed.
  /// - Throws: ``MMKVError/Code/storesAreOpen`` if any store is open in this
  ///   process, or ``MMKVError/Code/directoryUnreadable`` if the directory cannot be read.
  @discardableResult
  public func removeAllStores() throws(MMKVError) -> Int {
    var removedCount = 0
    var openIDs = [MMKVStore.ID]()
    for entry in try self.stores {
      do {
        if try self.removeStore(entry) {
          removedCount += 1
        }
      } catch  where error.code == .storeIsOpen {
        // A store whose files do not tell its identifier is named by the one it was opened
        // with.
        let id = entry.id ?? StoreStorage.openID(forRelativePath: entry.relativePath, in: self)
        guard let id else { throw error }
        openIDs.append(id)
      }
    }
    guard openIDs.isEmpty else {
      throw MMKVErrors.storesAreOpen(ids: openIDs.sorted(), directory: self)
    }
    return removedCount
  }
}

// MARK: - Backups

extension MMKVDirectory {
  /// Whether the store with this identifier has files whose contents match their checksum.
  ///
  /// Returns `false` for a missing store. If the files disagree after an interrupted rewrite,
  /// this can repair them from a matching journal under the exclusive lock. Recovery requires
  /// write access. An intact pair can be validated with read access alone.
  public func isStoreValid(id: MMKVStore.ID = .default) -> Bool {
    StoreStorage.isValid(id: id, in: self)
  }

  /// Copies the files of the store with this identifier into `backup`, replacing a copy that is
  /// already there.
  ///
  /// A backup is a directory of stores like any other, so its stores can be listed with
  /// ``stores``, opened to look at what they hold, and removed with ``removeStore(id:)``.
  ///
  /// ```swift
  /// let backups = MMKVDirectory(path: documentsPath + "/mmkv-backup")
  /// try directory.backUpStore(id: "settings", to: backups)
  /// ```
  ///
  /// This validates a snapshot under the source lock and keeps encrypted records encrypted.
  /// The first copy uses a hard link to publish its staged data file. Replacing a copy saves
  /// the prior records to its journal before writing in place.
  ///
  /// - Returns: Whether there was a store to back up.
  /// - Throws: ``MMKVError/Code/backupFailed`` if the files could not be
  ///   copied, ``MMKVError/Code/storeIsOpen`` if this process has the copy in `backup`
  ///   open, ``MMKVError/Code/storeIsSuspended`` if the store is suspended, or
  ///   ``MMKVError/Code/backupIsStoreDirectory`` if `backup` is this directory.
  @discardableResult
  public func backUpStore(
    id: MMKVStore.ID = .default,
    to backup: MMKVDirectory
  ) throws(MMKVError) -> Bool {
    try StoreStorage.backUp(id: id, in: self, to: backup)
  }

  /// Copies the files of every store in the directory into `backup`, including those ``stores``
  /// cannot name.
  ///
  /// - Returns: The number of stores backed up.
  /// - Throws: ``MMKVError/Code/storesNotBackedUp`` if some stores could
  ///   not be copied, ``MMKVError/Code/storesAreOpen`` if this process has stores in
  ///   `backup` open, ``MMKVError/Code/storeIsSuspended`` if a store is suspended,
  ///   ``MMKVError/Code/directoryUnreadable`` if the directory cannot be read, or
  ///   ``MMKVError/Code/backupIsStoreDirectory`` if `backup` is this directory.
  @discardableResult
  public func backUpAllStores(to backup: MMKVDirectory) throws(MMKVError) -> Int {
    try StoreStorage.backUpAll(in: self, to: backup)
  }

  /// Replaces the contents of the store with this identifier with those of its copy in
  /// `backup`, creating the store if it does not exist.
  ///
  /// A store that is open is reloaded, so every ``MMKVStore`` over it reads the restored values
  /// and its listeners are given a ``MMKVStore/ChangeBatch/Kind/wholeStore(_:)`` batch for
  /// ``MMKVStore/ChangeBatch/WholeStoreReason/restoredFromBackup``. Other processes that have
  /// the store open notice the change as they notice any other.
  ///
  /// Restore checks the backup and can recover an interrupted replacement from its journal.
  /// It journals the destination before overwriting it in place so other processes can keep
  /// their mappings. An encrypted store needs the key it was backed up with.
  ///
  /// - Returns: Whether `backup` held a copy of the store.
  /// - Throws: ``MMKVError/Code/backupInvalid`` if the copy does not match its
  ///   checksum, ``MMKVError/Code/restoreFailed`` if the store could not be
  ///   overwritten, which includes a store that is open as read-only,
  ///   ``MMKVError/Code/storeIsSuspended`` if the store is suspended, or
  ///   ``MMKVError/Code/backupIsStoreDirectory`` if `backup` is this directory.
  @discardableResult
  public func restoreStore(
    id: MMKVStore.ID = .default,
    from backup: MMKVDirectory
  ) throws(MMKVError) -> Bool {
    try StoreStorage.restore(id: id, in: self, from: backup)
  }

  /// Replaces the contents of every store that has a copy in `backup`, as
  /// ``restoreStore(id:from:)`` does. A store with no copy in `backup` is left alone.
  ///
  /// Nothing is restored if any copy fails its checksum, including a copy whose identifier
  /// cannot be recovered from its file name.
  ///
  /// - Returns: The number of stores restored.
  /// - Throws: ``MMKVError/Code/backupInvalid`` if a copy does not match its checksum,
  ///   ``MMKVError/Code/storesNotRestored`` if some stores could not be
  ///   overwritten, ``MMKVError/Code/storeIsSuspended`` if a store is suspended,
  ///   ``MMKVError/Code/directoryUnreadable`` if `backup` cannot be read, or
  ///   ``MMKVError/Code/backupIsStoreDirectory`` if `backup` is this directory.
  @discardableResult
  public func restoreAllStores(from backup: MMKVDirectory) throws(MMKVError) -> Int {
    try StoreStorage.restoreAll(in: self, from: backup)
  }
}
