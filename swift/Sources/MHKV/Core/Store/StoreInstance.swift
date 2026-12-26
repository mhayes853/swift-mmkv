// One open store: a port of MMKV's `MMKV` class (MMKV.cpp, MMKV_IO.cpp, MMKV_Android.cpp).
//
// The port follows the C++ closely, function by function. Where the C++ names a function, the
// Swift one has the same name. "The C++ core" in these files is MMKV's own, which the library
// shares files with and is tested against (see Reference/README.md).

/// One open store: its files, its lock, its listeners, and the gate that turns operations away
/// while it is suspended and once it is closed.
///
/// Every open of the same files in a process shares one instance, which ``StoreRegistry`` hands
/// out, so every ``MMKVStore`` over those files shares it too. It stays open until it is closed.
///
/// Thread-safe: every operation takes ``state``'s lock, and a multi-process store also takes a
/// file lock that excludes other processes and other copies of MMKV. The operations themselves
/// are ``StoreState``'s, which the lock hands out one at a time. Nothing here tells listeners
/// about a write: which writes they hear of is left to ``MMKVStore``, which names them to
/// ``operationDidFinish(writingTo:)``.
final class StoreInstance: Sendable {
  /// The identifier the store was opened with.
  let id: String
  let paths: StorePaths
  var path: String { self.paths.data }
  var metaFilePath: String { self.paths.meta }
  /// A single-process store takes no file lock, so it has nothing to suspend.
  let isMultiProcess: Bool
  let isReadOnly: Bool
  let state: StoreLock<StoreState>
  /// Only writable single-process stores schedule checks. Convert once, outside the write path.
  let compactionIdleNanos: UInt64?
  /// Turns operations away while the store is suspended, and once it is closed.
  let gate = StoreGate()
  let listeners: StoreListeners
  /// Watches for other processes' changes, and tells them of this one's, for a multi-process
  /// store that was opened to.
  let externalChanges: StoreExternalChangeCoordinator?
  /// Shared by every store over the instance, so that suspending one tells the observers of
  /// them all. A registrar tells observers apart by key path, and not by which store was read.
  let observationRegistrar = _ObservationRegistrar()

  convenience init(_ configuration: StoreConfiguration, root: String) {
    self.init(configuration, paths: StorePaths(id: configuration.id, root: root))
  }

  init(_ configuration: StoreConfiguration, paths: StorePaths) {
    let state = StoreState(configuration, paths: paths)
    self.id = configuration.id
    self.paths = paths
    self.isMultiProcess = state.isMultiProcess
    self.isReadOnly = state.isReadOnly
    self.compactionIdleNanos =
      state.isReadOnly || state.isMultiProcess
      ? nil : configuration.compaction.idleInterval?.clampedNanoseconds(minimum: .milliseconds(1))
    let externalChanges =
      state.isMultiProcess
      ? StoreExternalChangeCoordinator(
        metaFilePath: paths.meta,
        configuration: configuration.externalChanges
      )
      : nil
    self.externalChanges = externalChanges
    self.listeners = StoreListeners(externalChanges: externalChanges)
    self.state = StoreLock(state)
    externalChanges?.attach(to: self)
  }

  /// Runs `body` with the state, then notes for the listeners what `body` noticed of another
  /// process's changes. It runs whether or not the store is suspended or closed.
  @inline(__always)
  func withState<R>(_ body: (inout StoreState) -> R) -> R {
    if !self.isMultiProcess {
      return self.state.withLock { state in
        let result = body(&state)
        if let interval = self.compactionIdleNanos {
          self.recordActivity(in: &state, intervalNanos: interval)
        }
        return result
      }
    }
    let (result, change) = self.state.withLock { state in
      let result = body(&state)
      if state.tracksChangedKeys && state.changeTracker == nil {
        state.buildChangeTrackerIfNeeded()
      }
      return (result, state.takePendingContentChange())
    }
    if let change {
      self.listeners.markExternalChange(change)
    }
    return result
  }

  /// Runs an operation on the store, unless the store is suspended or closed.
  ///
  /// - Returns: `nil`, without running `body`, if the store is suspended or closed.
  @inline(__always)
  func perform<R>(_ body: (inout StoreState) -> R) -> R? {
    guard let pass = self.gate.enter() else { return nil }
    defer { self.gate.leave(pass) }
    return self.withState(body)
  }

  /// Tells listeners about anything an operation noticed while it held the locks, and then
  /// about the write to `key` if the operation made one. Called once an operation has returned.
  @inline(__always)
  func operationDidFinish(writingTo key: String? = nil) {
    self.listeners.deliverChanges(afterWritingTo: key)
  }

  /// Loads the files if they are not loaded, and says whether the data, though intact, could not
  /// be decoded: the store is encrypted with another key than the one it was opened with.
  func loadAndCheckForWrongEncryptionKey() -> Bool {
    self.withState {
      $0.checkLoadData()
      return $0.hasUndecodableData
    }
  }

  /// Whether the data last loaded was intact but could not be decoded.
  var hasUndecodableData: Bool {
    self.withState { $0.hasUndecodableData }
  }
}

// MARK: - Listeners

extension StoreInstance {
  /// Adds `listener`, after starting to tell which keys another process changes, which a
  /// multi-process store does once something listens to it.
  ///
  /// From then on it keeps a fingerprint of each value, until its memory is cleared or its
  /// files are released, and builds the fingerprints again at the next operation after that.
  func subscribe(_ listener: @escaping StoreListeners.Listener) -> MMKVSubscription {
    self.trackChangedKeys()
    return self.listeners.subscribe(listener)
  }

  /// A suspended store starts at its next operation once it is resumed, and a change that
  /// operation notices is one to any key.
  ///
  /// Loading the store can notice another process's changes, which the listeners it already has
  /// are told about straight away.
  private func trackChangedKeys() {
    guard self.isMultiProcess else { return }
    let didLoad: Void? = self.perform { state in
      state.tracksChangedKeys = true
      state.checkLoadData()
    }
    guard didLoad == nil else {
      self.operationDidFinish()
      return
    }
    guard !self.isClosed else { return }
    self.state.withLock { $0.tracksChangedKeys = true }
  }
}

/// Calls `body` with the UTF-8 bytes of `key`, without copying them when the string is stored
/// contiguously.
@inline(__always)
func withKeyBytes<R>(_ key: String, _ body: (UnsafeRawBufferPointer) -> R) -> R {
  var key = key
  return key.withUTF8 { body(UnsafeRawBufferPointer($0)) }
}

/// Everything about an open store that changes, with the operations on it. ``StoreInstance``'s
/// lock owns it, so it is only ever reached by one thread, through one `inout`, at a time.
struct StoreState: ~Copyable {
  let id: String
  let paths: StorePaths
  /// The journal's descriptor, open from the store's first rewrite until its memory is given up.
  var journalDescriptor: Int32 = -1
  let isMultiProcess: Bool
  let isReadOnly: Bool
  let expectedCapacity: Int
  let adaptiveGrowthLimit: Int
  let fileSystem: FileSystem

  /// Where each key's latest record is in a plain-text store (`m_dic`).
  var dic = RecordIndex()
  /// Each key's entry in an encrypted store (`m_dicCrypt`).
  var dicCrypt = CryptIndex()
  /// The cryptor of an encrypted store, whose state is the end of the data (`m_crypter`).
  var crypter: AESCryptor?
  /// The stream's state where the last appended record started, if its value is left in the file
  /// (`t_status`).
  var appendState: CipherState?
  var file: MemoryFile
  var metaFile: MemoryFile
  var metaInfo = MetaInfo()
  /// Where the next record is written (`m_output`), relative to the start of the data.
  var output: OutputState?
  /// How many bytes of data follow the header (`m_actualSize`).
  var actualSize = 0
  var crcDigest: UInt32 = 0
  var needLoadFromFile = true
  var hasFullWriteback = false
  /// Lets the outer operation schedule work only after the index is up to date.
  var didAppend = false
  var pendingCompaction: PendingCompaction?
  /// A second space shortage before this deadline can justify a larger mapping.
  var adaptiveGrowthDeadline: MonotonicInstant?
  var hasStartedLoading = false
  /// Whether the data last loaded had its checksum but could not be decoded, which means the
  /// store was opened with the wrong encryption key, or with none. Nothing is written over such
  /// data except by ``clearAll(keepSpace:)``.
  var hasUndecodableData = false

  fileprivate var processLockFailed = false

  let recoverOnError: Bool
  let itemSizeLimit: UInt32
  var enableKeyExpire = false
  var expiredInSeconds: UInt32 = 0
  var enableCompareBeforeSet = false

  /// What operations noticed of another process's changes, which ``StoreInstance`` notes for
  /// the listeners once the operation ends.
  var pendingContentChange: ContentChange?
  /// Whether to tell which keys another process changed. See StoreInstance+ChangeTracking.swift.
  var tracksChangedKeys = false
  /// The fingerprints of the values, while ``tracksChangedKeys`` is set and they are built.
  var changeTracker: ChangeTracker?

  /// The position and size of the output, as `CodedOutputData` keeps them. The size is fixed when
  /// the output is created, as the C++ one is.
  struct OutputState {
    var position: Int
    let size: Int

    var spaceLeft: Int {
      self.size <= self.position ? 0 : self.size - self.position
    }
  }

  init(_ configuration: StoreConfiguration, paths: StorePaths) {
    self.id = configuration.id
    self.isMultiProcess = configuration.isMultiProcess
    self.isReadOnly = configuration.isReadOnly
    self.fileSystem = configuration.fileSystem
    self.paths = paths
    if paths.directory != paths.root { makeDirectories(paths.directory) }
    let expectedCapacity = max(
      pageSize,
      roundUp(max(configuration.expectedCapacity, 0), toMultipleOf: pageSize)
    )
    self.expectedCapacity = expectedCapacity
    self.adaptiveGrowthLimit =
      configuration.isReadOnly || configuration.isMultiProcess
      ? 0 : configuration.growth.adaptiveLimit
    self.file = MemoryFile(
      path: paths.data,
      expectedCapacity: expectedCapacity,
      isReadOnly: configuration.isReadOnly,
      isMayflyFD: true,
      fileSystem: configuration.fileSystem
    )
    #if os(Android)
      // Android keeps the metadata file open, and always locks it with flock.
      let metaFile = MemoryFile(
        path: paths.meta,
        expectedCapacity: pageSize,
        isReadOnly: configuration.isReadOnly,
        isMayflyFD: false,
        fileSystem: configuration.fileSystem
      )
    #else
      let metaFile = MemoryFile(
        path: paths.meta,
        isReadOnly: configuration.isReadOnly,
        isMayflyFD: !configuration.isMultiProcess,
        fileSystem: configuration.fileSystem
      )
    #endif
    self.metaFile = metaFile
    self.recoverOnError = configuration.recoverOnError
    self.itemSizeLimit = configuration.itemSizeLimit
    if let key = configuration.encryptionKey, !key.isEmpty {
      self.crypter = AESCryptor(key: key, isAES256: configuration.isAES256)
    }
    // Compare-before-set does nothing in an encrypted store.
    if configuration.compareBeforeSet && self.crypter == nil {
      self.enableCompareBeforeSet = true
    }
  }

  deinit {
    if self.journalDescriptor >= 0 {
      _ = self.fileSystem.close(self.journalDescriptor)
    }
  }

  mutating func notifyContentChanged(_ change: ContentChange) {
    if self.pendingContentChange == nil {
      self.pendingContentChange = change
    } else {
      self.pendingContentChange!.merge(change)
    }
  }

  /// What another process changed since this was last asked, if anything was noticed.
  @inline(__always)
  mutating func takePendingContentChange() -> ContentChange? {
    guard let change = self.pendingContentChange else { return nil }
    self.pendingContentChange = nil
    return change
  }

  var isFileValid: Bool {
    self.file.isFileValid && self.metaFile.isFileValid
  }

  var isCompareBeforeSetEnabled: Bool {
    self.enableCompareBeforeSet && !self.enableKeyExpire && self.crypter == nil
  }

  /// The number of keys in the index.
  var indexCount: Int {
    self.crypter == nil ? self.dic.count : self.dicCrypt.count
  }

  /// The start of the data in the mapped file, which locations are measured from.
  var dataBase: UnsafeRawPointer? {
    self.file.memory.map { UnsafeRawPointer($0 + fixed32Size) }
  }

  /// Whether the store can be written, warning that it cannot when it is read-only, as MMKV's
  /// writing operations check first.
  @inline(__always)
  func checkWritable(function: StaticString = #function) -> Bool {
    if self.isReadOnly {
      Log.warning("[\(self.id)] file readonly", function: function)
      return false
    }
    return true
  }

  /// Whether the data could be decoded, warning that it could not when it could not.
  func checkDecodable(function: StaticString = #function) -> Bool {
    if self.hasUndecodableData {
      Log.warning("[\(self.id)] wrong encryption key", function: function)
      return false
    }
    return true
  }

  /// Whether both files are mapped. A write needs the metadata to commit the new data.
  @inline(__always)
  func checkFileValid(function: StaticString = #function) -> Bool {
    guard self.isFileValid else {
      Log.warning("[\(self.id)] file not valid", function: function)
      return false
    }
    return true
  }

  /// Takes the file lock of `type`. A single-process store has none.
  @inline(__always)
  mutating func lockProcess(_ type: LockType) -> Bool {
    !self.isMultiProcess || (!self.processLockFailed && self.metaFile.lock(type))
  }

  @inline(__always)
  func unlockProcess(_ type: LockType) {
    if self.isMultiProcess { self.metaFile.unlock(type) }
  }
}

// MARK: - Reads

extension StoreInstance {
  /// Calls `body` with the value stored under `key`, without its expiry time, while the locks are
  /// held, as each of MMKV's typed getters does.
  ///
  /// - Returns: `nil` if the key has no value, `body` cannot read it, or the store is suspended
  ///   or closed.
  @inline(__always)
  func withValue<R>(
    forKey key: String,
    _ body: (UnsafeRawBufferPointer) throws(CodingError) -> R
  ) -> R? {
    guard !key.isEmpty else { return nil }
    return withKeyBytes(key) { key in
      self.perform { $0.withValue(forKey: key, body) } ?? nil
    }
  }

  func bool(forKey key: String) -> Bool? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.bool(data) }
  }

  func int32(forKey key: String) -> Int32? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.int32(data) }
  }

  func uint32(forKey key: String) -> UInt32? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.uint32(data) }
  }

  func int64(forKey key: String) -> Int64? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.int64(data) }
  }

  func uint64(forKey key: String) -> UInt64? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.uint64(data) }
  }

  func float(forKey key: String) -> Float? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.float(data) }
  }

  func double(forKey key: String) -> Double? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.double(data) }
  }

  /// Copies the bytes of a string or raw bytes directly into `buffer` if they fit, without an
  /// intermediate allocation. Returns the value's byte count, or `nil` if the key has no value.
  func copyBytes(forKey key: String, into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    self.withValue(forKey: key) { (data) throws(CodingError) in
      let value = try ValueDecoding.bytes(data)
      if value.count <= buffer.count, let source = value.baseAddress, let dest = buffer.baseAddress,
        value.count > 0
      {
        dest.copyMemory(from: source, byteCount: value.count)
      }
      return value.count
    }
  }

  /// Calls `body` with the bytes of a string or of raw bytes where the store has them, which
  /// for a store that is not encrypted is in its mapped file, without copying them.
  ///
  /// `body` is the caller's code, and runs with the store's lock held, and for a multi-process
  /// store its shared file lock. It must not use the store: its state is in use, so reaching it
  /// again stops the process. Other threads that use the store wait for `body` to return.
  ///
  /// - Returns: The result of `body`, or `nil`, without calling it, if the key has no value, or
  ///   the store is suspended or closed.
  func withBytes<R, E: Error>(
    forKey key: String,
    _ body: (RawSpan) throws(E) -> R
  ) throws(E) -> R? {
    guard !key.isEmpty, self.gate.enterScope() else { return nil }
    defer { self.gate.leaveScope() }
    var result: Result<R, E>?
    withKeyBytes(key) { key in
      self.withState { state in
        state.withValue(forKey: key) { (data) throws(CodingError) in
          let bytes = try ValueDecoding.bytes(data)
          result = Result { () throws(E) -> R in try body(bytes.bytes) }
        }
      }
    }
    return try result?.get()
  }

  /// A string, decoded straight out of the file.
  func string(forKey key: String) -> String? {
    self.withValue(forKey: key) { (data) throws(CodingError) in
      String(decoding: try ValueDecoding.bytes(data), as: UTF8.self)
    }
  }

  func strings(forKey key: String) -> [String]? {
    self.withValue(forKey: key) { (data) throws(CodingError) in try ValueDecoding.strings(data) }
  }
}

extension StoreState {
  mutating func withValue<R>(
    forKey key: UnsafeRawBufferPointer,
    _ body: (UnsafeRawBufferPointer) throws(CodingError) -> R
  ) -> R? {
    guard self.lockProcess(.shared) else { return nil }
    defer { self.unlockProcess(.shared) }
    let data = self.getDataForKey(key)
    guard data.count > 0 else { return nil }
    do throws(CodingError) {
      return try data.withBytes(body)
    } catch {
      Log.error("cannot read the value of a key in [\(self.id)]: \(error)")
      return nil
    }
  }
}

// MARK: - Writes

extension StoreInstance {
  /// Stores `value` under `key`. A read-only store refuses the write, and an expiring write
  /// first turns on expiry for the whole store.
  ///
  /// - Parameter expiresInSeconds: How long to keep the value, or 0 to keep it until it is removed.
  /// - Returns: Whether the value was stored. It is not while the store is suspended, or once
  ///   it is closed.
  @inline(__always)
  func set(_ value: EncodedValue, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    // MMKV only refuses a read-only write when it has to grow the file, and overwriting a key
    // in place would write into the read-only mapping, so they are all refused here.
    if self.isReadOnly {
      return false
    }
    return withKeyBytes(key) { key in
      self.perform { $0.set(value, forKey: key, expiresInSeconds: expiresInSeconds) } ?? false
    }
  }
}

extension StoreState {
  /// MMKV's typed `set(value, key, expireDuration)`, after turning on expiry for a store that
  /// has none when the write asks for one.
  mutating func set(
    _ value: EncodedValue,
    forKey key: UnsafeRawBufferPointer,
    expiresInSeconds: UInt32
  ) -> Bool {
    if expiresInSeconds != 0 && !self.enableKeyExpire && !self.enableAutoKeyExpire(0) {
      return false
    }
    guard !key.isEmpty else { return false }
    switch value {
    case .bytes(let bytes):
      return self.setDataForKey(bytes, key, expireDuration: expiresInSeconds, isDataHolder: true)
    case .strings:
      return value.withEncoded(expiry: nil) { data in
        self.setDataForKey(data, key, expireDuration: expiresInSeconds, isDataHolder: false)
      } ?? false
    default:
      guard self.lockProcess(.exclusive) else { return false }
      defer { self.unlockProcess(.exclusive) }
      self.checkLoadData()
      let expiry: UInt32? =
        self.enableKeyExpire
        ? Self.expirationTime(after: expiresInSeconds) : nil
      // Every primitive value plus an optional 4-byte expiry fits in at most 14 bytes.
      var stack: (UInt64, UInt64) = (0, 0)
      return withUnsafeMutableBytes(of: &stack) { raw in
        let base = raw.baseAddress!
        var count = 0
        switch value {
        case .bool(let v):
          base.storeBytes(of: UInt8(v ? 1 : 0), as: UInt8.self)
          count = 1
        case .int32(let v):
          if v >= 0 {
            count = writeVarintUnchecked(UInt64(UInt32(v)), to: base)
          } else {
            count = writeVarintUnchecked(UInt64(bitPattern: Int64(v)), to: base)
          }
        case .uint32(let v):
          count = writeVarintUnchecked(UInt64(v), to: base)
        case .int64(let v):
          count = writeVarintUnchecked(UInt64(bitPattern: v), to: base)
        case .uint64(let v):
          count = writeVarintUnchecked(v, to: base)
        case .float(let v):
          base.storeBytes(of: v.bitPattern.littleEndian, as: UInt32.self)
          count = 4
        case .double(let v):
          base.storeBytes(of: v.bitPattern.littleEndian, as: UInt64.self)
          count = 8
        case .bytes, .strings:
          return false
        }
        if let expiry {
          base.storeBytes(of: expiry.littleEndian, toByteOffset: count, as: UInt32.self)
          count += 4
        }
        return self.setDataForKey(
          UnsafeRawBufferPointer(start: base, count: count),
          key,
          isDataHolder: false
        )
      }
    }
  }

  /// `setDataForKey(data, key, expireDuration, isDataHolder)`: adds the expiry time when the store
  /// has expiring keys.
  mutating func setDataForKey(
    _ data: UnsafeRawBufferPointer,
    _ key: UnsafeRawBufferPointer,
    expireDuration: UInt32,
    isDataHolder: Bool
  ) -> Bool {
    if !isDataHolder && data.isEmpty {
      return false
    }
    guard self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    self.checkLoadData()
    guard self.enableKeyExpire else {
      return self.setDataForKey(data, key, isDataHolder: isDataHolder)
    }
    guard data.count <= maximumDataSize else {
      Log.error("[\(self.id)] reject value too large to encode: \(data.count)")
      return false
    }
    let encodedLength =
      data.count + (isDataHolder ? pbRawVarint32Size(UInt32(data.count)) : 0) + fixed32Size
    guard encodedLength <= maximumDataSize else {
      Log.error("[\(self.id)] reject expiring value too large to encode: \(data.count)")
      return false
    }
    let time = Self.expirationTime(after: expireDuration)
    // On the stack unless the value is large.
    return withUnsafeTemporaryAllocation(byteCount: encodedLength, alignment: 1) { buffer in
      var output = CodedOutput(buffer)
      do throws(CodingError) {
        if isDataHolder {
          try output.writeData(data)
        } else {
          try output.writeRawData(data)
        }
        try output.writeRawLittleEndian32(time)
      } catch {
        return false
      }
      return self.setDataForKey(UnsafeRawBufferPointer(buffer), key, isDataHolder: false)
    }
  }
}

// MARK: - Keys

extension StoreInstance {
  /// The number of keys, without those that have expired (`count(true)`).
  var count: Int {
    self.perform { state in
      state.checkLoadData()
      state.filterExpiredKeysBeforeListing()
      return state.indexCount
    } ?? 0
  }

  /// Every key, without those that have expired (`allKeys(true)`), in no particular order.
  var keys: [String] {
    self.perform { $0.allKeys() } ?? []
  }

  func contains(_ key: String) -> Bool {
    withKeyBytes(key) { key in
      self.perform { $0.contains(key) } ?? false
    }
  }
}

extension StoreState {
  mutating func allKeys() -> [String] {
    var keys = [String]()
    // A plain-text store's keys are read from the file, which another process must not rewrite
    // or shrink meanwhile. Take the shared lock once; only filter expired keys when enabled.
    guard self.lockProcess(.shared) else { return keys }
    defer { self.unlockProcess(.shared) }
    self.checkLoadData()
    if self.enableKeyExpire {
      self.filterExpiredKeysBeforeListing()
      self.checkLoadData()
    }
    if self.crypter != nil {
      keys.reserveCapacity(self.dicCrypt.count)
      self.dicCrypt.forEachEntry { slot, _ in
        keys.append(String(decoding: self.dicCrypt.key(at: slot), as: UTF8.self))
      }
    } else if let base = self.dataBase {
      keys.reserveCapacity(self.dic.count)
      self.dic.forEachRecord { _, location in
        keys.append(String(decoding: RecordIndex.key(at: location, in: base), as: UTF8.self))
      }
    }
    return keys
  }

  mutating func filterExpiredKeysBeforeListing() {
    guard self.enableKeyExpire else { return }
    if self.isReadOnly {
      self.filterExpiredKeys()
    } else {
      guard self.lockProcess(.exclusive) else { return }
      defer { self.unlockProcess(.exclusive) }
      // The rewrite keeps only the records this instance knows of, so it must know of them all.
      self.checkLoadData()
      self.fullWriteback(onlyWhileExpire: true)
    }
  }

  mutating func contains(_ key: UnsafeRawBufferPointer) -> Bool {
    // Looking a key up compares it with the keys in the file, as ``allKeys()`` reads them.
    guard self.lockProcess(.shared) else { return false }
    defer { self.unlockProcess(.shared) }
    self.checkLoadData()
    if !self.enableKeyExpire {
      return self.crypter == nil
        ? self.dic.slot(of: key, base: self.dataBase) != nil
        : self.dicCrypt.contains(key)
    }
    return self.getDataWithoutMTimeForKey(key).count != 0
  }
}

// MARK: - Removal

extension StoreInstance {
  @discardableResult
  func removeValue(forKey key: String) -> Bool {
    withKeyBytes(key) { key in
      self.perform { $0.removeValue(forKey: key) } ?? false
    }
  }

  /// Removes several keys and rewrites the file once (`removeValuesForKeys`).
  @discardableResult
  func removeValues(forKeys keys: [String]) -> Bool {
    if self.isReadOnly {
      Log.warning("[\(self.id)] file readonly")
      return false
    }
    if keys.isEmpty {
      return true
    }
    if keys.count == 1 {
      return self.removeValue(forKey: keys[0])
    }
    return self.perform { $0.removeValues(forKeys: keys) } ?? false
  }
}

extension StoreState {
  @discardableResult
  mutating func removeValue(forKey key: UnsafeRawBufferPointer) -> Bool {
    guard !key.isEmpty, self.checkWritable() else { return false }
    guard self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    self.checkLoadData()
    return self.removeDataForKey(key)
  }

  mutating func removeValues(forKeys keys: [String]) -> Bool {
    guard self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    self.checkLoadData(checkingFileSize: true)
    var deleteCount = 0
    for key in keys {
      let removed = withKeyBytes(key) { key in
        self.crypter == nil
          ? self.dic.remove(key, base: self.dataBase) != nil
          : self.dicCrypt.remove(key)
      }
      deleteCount += removed ? 1 : 0
    }
    guard deleteCount > 0 else { return true }
    self.hasFullWriteback = false
    let didWriteBack = self.fullWriteback()
    if !didWriteBack {
      self.clearMemoryCache()
    }
    return didWriteBack
  }

  mutating func removeDataForKey(_ key: UnsafeRawBufferPointer) -> Bool {
    guard !key.isEmpty else { return false }
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    if self.crypter != nil {
      guard self.dicCrypt.contains(key) else { return false }
      self.hasFullWriteback = false
      guard self.appendDataWithKey(empty, key: key, isDataHolder: false) != nil else {
        return false
      }
      self.dicCrypt.remove(key)
      return true
    }
    guard let slot = self.dic.slot(of: key, base: self.dataBase) else { return false }
    let version = self.dic.version
    self.hasFullWriteback = false
    let result = self.appendDataWithKey(
      empty,
      key: key,
      isDataHolder: false,
      checkLimitAfterSpace: !self.enableKeyExpire
    )
    guard result != nil else { return false }
    // Making space can remove expired keys, which moves others between slots.
    if self.dic.version == version {
      self.dic.remove(at: slot)
    } else {
      self.dic.remove(key, base: self.dataBase)
    }
    return true
  }
}

// MARK: - Locking

extension StoreInstance {
  /// Runs `body` with the instance's recursive lock held, and for a multi-process store its
  /// exclusive file lock.
  ///
  /// Listeners are not told about a change while the lock is held: about an external one because
  /// a listener that waits on another thread would deadlock against it, and about a key so that
  /// they never see part of what `body` writes. They are told once the outermost call releases
  /// the lock.
  ///
  /// While the store is suspended, and once it is closed, `body` runs without the lock, and
  /// every operation in it is turned away.
  func withExclusiveLock<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
    guard self.gate.enterScope(isHeldAcrossCalls: false) else { return try body() }
    self.state.lock()
    guard self.state.withLock({ $0.lockProcess(.exclusive) }) else {
      // The generic body still needs to return a value. Refuse even nested operations
      // for the entire scope, including after a transient lock failure.
      let previous = self.state.withLock { state in
        defer { state.processLockFailed = true }
        return state.processLockFailed
      }
      defer {
        self.state.withLock { $0.processLockFailed = previous }
        self.state.unlock()
        self.gate.leaveScope(isHeldAcrossCalls: false)
      }
      return try body()
    }
    self.listeners.beginDeferringChanges()
    defer { self.unlockExclusive(isHeldAcrossCalls: false) }
    return try body()
  }

  /// Takes the lock as ``withExclusiveLock(_:)`` does, until a matching
  /// ``unlockExclusive(isHeldAcrossCalls:)`` on the same thread.
  ///
  /// - Parameter isHeldAcrossCalls: Whether the unlock is a later call of the caller's, and not
  ///   the end of a body. Only such a lock can be given up by an unlock that is one too.
  /// - Returns: Whether the lock was taken. It is not while the store is suspended, and once it
  ///   is closed.
  @discardableResult
  func lockExclusive(isHeldAcrossCalls: Bool = true) -> Bool {
    guard self.gate.enterScope(isHeldAcrossCalls: isHeldAcrossCalls) else { return false }
    self.state.lock()
    guard self.state.withLock({ $0.lockProcess(.exclusive) }) else {
      self.state.unlock()
      self.gate.leaveScope(isHeldAcrossCalls: isHeldAcrossCalls)
      return false
    }
    self.listeners.beginDeferringChanges()
    return true
  }

  /// Gives up what a ``lockExclusive(isHeldAcrossCalls:)`` with the same argument took on the
  /// calling thread.
  ///
  /// - Returns: Whether there was anything to give up. A thread that holds no lock across calls
  ///   has none: it took nothing, or took it on another thread.
  @discardableResult
  func unlockExclusive(isHeldAcrossCalls: Bool = true) -> Bool {
    guard !isHeldAcrossCalls || self.gate.isInScopeHeldAcrossCalls else { return false }
    self.listeners.endDeferringChanges()
    self.withState { $0.unlockProcess(.exclusive) }
    self.state.unlock()
    self.gate.leaveScope(isHeldAcrossCalls: isHeldAcrossCalls)
    self.listeners.deliverChanges()
    return true
  }
}

// MARK: - Suspension and closing

extension StoreInstance {
  var isSuspended: Bool {
    self.gate.isSuspended
  }

  /// Turns operations away, and waits for those under way, so that nothing holds the file lock.
  func suspend() {
    guard self.isMultiProcess else { return }
    self.externalChanges?.setSuspended(true)
    self.gate.suspend()
  }

  /// Waits for the operations under way, if the store is suspended.
  func waitForSuspension() {
    self.gate.waitForSuspension()
  }

  /// - Returns: Whether the store was suspended.
  func resume() -> Bool {
    guard self.gate.resume() else { return false }
    if let coordinator = self.externalChanges {
      if self.listeners.hasListeners {
        // Load the file if it was subscribed while suspended, and catch up its metadata and
        // fingerprints so the coordinator does not emit a duplicate batch after `.resumed`.
        self.checkContentChanged()
        self.listeners.discardPendingExternalChanges()
      }
      coordinator.setSuspended(false)
    }
    return true
  }

  var isClosed: Bool {
    self.gate.isClosed
  }

  /// Turns every operation away for good, and once nothing is using the instance forgets it,
  /// so that the next open of its files makes a new one, and unmaps and closes its files.
  ///
  /// - Returns: Whether this call closed the store, rather than finding it closed.
  func close() -> Bool {
    self.externalChanges?.close()
    return self.gate.close { StoreRegistry.close(self) }
  }

  /// Unmaps and closes the instance's files, for an instance that is never used again.
  func releaseFiles() {
    self.state.withLock { state in
      state.tracksChangedKeys = false
      state.clearMemoryCache()
      // An instance that has not loaded yet skips that, but may have mapped the file.
      state.file.clearMemoryCache()
      state.metaFile.clearMemoryCache()
    }
  }
}

// MARK: - Maintenance

extension StoreInstance {
  /// The size of the data file.
  var totalSize: Int {
    self.perform { state in
      state.checkLoadData(checkingFileSize: true)
      return state.file.size
    } ?? 0
  }

  /// The number of bytes of data in the file.
  var dataSize: Int {
    self.perform { state in
      state.checkLoadData()
      return state.actualSize
    } ?? 0
  }

  func checkContentChanged() {
    self.perform { $0.checkLoadData() }
  }

  /// Checks whether the store's mapped metadata differs from what this instance last loaded,
  /// and if so acquires the shared file lock and reloads within the same in-process lock.
  ///
  /// When the metadata is unchanged, no file lock is taken.
  ///
  /// - Parameter blocking: Whether to wait for the in-process store lock if another thread is
  ///   currently using the store. Pass `false` from a shared poller so one busy store never
  ///   stalls others.
  /// - Returns: Whether the store reloaded (or attempted to reload) because the metadata differed.
  @discardableResult
  func checkContentChangedIfNeeded(blocking: Bool = false) -> Bool {
    guard self.isMultiProcess, let pass = self.gate.enter() else { return false }
    defer { self.gate.leave(pass) }
    func check(_ state: inout StoreState) -> (Bool, ContentChange?) {
      guard !state.needLoadFromFile, state.metaFile.isFileValid,
        let memory = state.metaFile.memory,
        !MetaInfo.Summary(reading: memory).describes(state.metaInfo)
      else {
        return (false, nil)
      }
      state.checkLoadData()
      state.buildChangeTrackerIfNeeded()
      return (true, state.takePendingContentChange())
    }
    let (didCheck, change) =
      blocking ? self.state.withLock(check) : (self.state.tryWithLock(check) ?? (false, nil))
    if let change {
      self.listeners.markExternalChange(change)
    }
    return didCheck
  }

  /// Whether the store's file records when each key expires (`isExpirationEnabled`). Another
  /// process may have changed that since the file was last read, so it is read again.
  var isExpiryEnabled: Bool {
    self.perform { state in
      state.checkLoadData()
      return state.enableKeyExpire
    } ?? false
  }

  /// Rewrites the file without its expiry times, keeping every key that has not expired
  /// (`disableAutoKeyExpire`).
  ///
  /// - Returns: Whether the file was rewritten, or had no expiry times to begin with, or `nil`
  ///   if the store is suspended or closed.
  func disableExpiry() -> Bool? {
    let didDisable = self.perform { state in
      guard state.lockProcess(.exclusive) else { return false }
      defer { state.unlockProcess(.exclusive) }
      // The rewrite keeps every key the index holds, and it holds an expired key until it is
      // asked to look for them.
      state.checkLoadData()
      state.filterExpiredKeysBeforeListing()
      return state.disableAutoKeyExpire()
    }
    if didDisable == true {
      self.listeners.markLocalFileWrite()
    }
    return didDisable
  }

  /// Returns false on a lock or flush failure and nil when the store is unavailable.
  @discardableResult
  func sync(synchronously: Bool = true) -> Bool? {
    defer { self.externalChanges?.flushPendingPost() }
    return self.perform {
      synchronously ? $0.checkpoint() : $0.sync(synchronously: false)
    }
  }

  /// Compacts the file and shrinks it by halves while it is more than twice its data, but not below
  /// the expected capacity (`trim`).
  func trim() {
    self.perform { $0.trim() }
  }

  /// Lets go of the in-memory copy of the contents and of the mapping of the data file, so that
  /// the next operation loads the file again (`clearMemoryCache`).
  func clearMemoryCache() {
    self.perform { $0.clearMemoryCache() }
  }

  /// Removes every key, shrinking the file back to the expected capacity unless `keepSpace`
  /// (`clearAll`).
  func clearAll(keepSpace: Bool = false) {
    if self.perform({ $0.clearAll(keepSpace: keepSpace) }) != nil {
      self.listeners.markLocalFileWrite()
    }
  }

  /// Re-encrypts the store with `key`, or decrypts it when `key` is `nil` (`reKey`).
  ///
  /// - Returns: Whether the store was re-encrypted, or `nil` if it is suspended or closed.
  func rekey(key: [UInt8]?, isAES256: Bool) -> Bool? {
    let didRekey = self.perform { $0.rekey(key: key, isAES256: isAES256) }
    if didRekey == true {
      self.listeners.markLocalFileWrite()
    }
    return didRekey
  }
}

extension StoreState {
  @discardableResult
  mutating func sync(synchronously: Bool = true) -> Bool {
    guard self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    guard !self.needLoadFromFile, self.isFileValid else { return false }
    return self.file.msync(synchronously: synchronously)
      && self.metaFile.msync(synchronously: synchronously)
  }

  /// Makes the data as it is now what a load falls back to, once the drive has it.
  ///
  /// The C++ core records a fallback only when it rewrites the file, and never has the drive
  /// write anything out. The system writes the two files' pages out in its own time and order, so
  /// after a loss of power the metadata on the drive can describe data that is not there. A load
  /// then falls back to the last rewrite, however much was synced since.
  ///
  /// The data goes to the drive first, so the fallback never describes data the drive lacks. Any
  /// size and checksum the data once had stay valid until the next rewrite, which records its
  /// own, because records are only ever appended in between.
  mutating func checkpoint() -> Bool {
    // Releasing memory unmaps the data, but does not flush or confirm earlier writes.
    // Leave a store that has never loaded alone.
    guard self.hasStartedLoading, !self.isReadOnly else { return true }
    guard self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    // What another process appended is part of what the drive is given.
    self.checkLoadData()
    guard !self.needLoadFromFile, self.isFileValid, self.file.syncToDrive() else { return false }
    let size = UInt32(truncatingIfNeeded: self.actualSize)
    if !self.hasUndecodableData
      && (self.metaInfo.lastActualSize != size || self.metaInfo.lastCRCDigest != self.crcDigest)
    {
      self.metaInfo.lastActualSize = size
      self.metaInfo.lastCRCDigest = self.crcDigest
      self.metaInfo.writeLastConfirmed(to: self.metaFile.memory!)
      self.metaFile.didChange(0..<MetaInfo.size)
    }
    return self.metaFile.syncToDrive()
  }
}

// MARK: - Import

extension StoreInstance {
  /// Copies every key and value of `source` into this store, replacing the keys it already has
  /// (`importFrom`).
  ///
  /// The C++ core copies the keys in the order of its hash table. This copies them in the order
  /// they are in the source's file, so the two cores write the same records in a different order.
  ///
  /// - Returns: The number of keys copied, which is none while either store is suspended, or
  ///   once either is closed.
  func importAll(from source: StoreInstance) -> Int {
    guard source !== self else { return 0 }
    if self.isReadOnly {
      Log.warning("[\(self.id)] file readonly")
      return 0
    }
    guard let pass = self.gate.enter() else { return 0 }
    defer { self.gate.leave(pass) }
    guard let sourcePass = source.gate.enter() else { return 0 }
    defer { source.gate.leave(sourcePass) }
    // Lock a pair of stores in a stable order, across processes too, so two imports in opposite
    // directions cannot deadlock.
    let sourceFirst =
      source.path < self.path
      || (source.path == self.path && ObjectIdentifier(source) < ObjectIdentifier(self))
    let (first, second) = sourceFirst ? (source, self) : (self, source)
    let count = first.withState { first in
      second.withState { second in
        guard first.lockProcess(.exclusive) else { return 0 }
        defer { first.unlockProcess(.exclusive) }
        guard second.lockProcess(.exclusive) else { return 0 }
        defer { second.unlockProcess(.exclusive) }
        return sourceFirst
          ? StoreState.importAll(into: &second, from: &first)
          : StoreState.importAll(into: &first, from: &second)
      }
    }
    if count > 0 {
      self.listeners.markLocalFileWrite()
    }
    return count
  }
}

extension StoreState {
  /// `importFrom`, with both stores' exclusive file locks held.
  static func importAll(into target: inout StoreState, from source: inout StoreState) -> Int {
    target.checkLoadData(checkingFileSize: true)
    source.checkLoadData()
    guard target.isFileValid, source.isFileValid else {
      Log.warning("[\(target.id)] or [\(source.id)] file not valid")
      return 0
    }
    let time = Self.expirationTime(after: target.expiredInSeconds)
    var count = 0
    for key in source.keysInRecordOrder() {
      // Copied, because the source may move its records while this store is written.
      let didSet = key.bytes.withUnsafeBytes { key in
        var value = source.getDataForKey(key).array
        guard !value.isEmpty else { return false }
        if target.enableKeyExpire {
          withUnsafeBytes(of: time.littleEndian) { value.append(contentsOf: $0) }
        }
        return value.withUnsafeBytes { target.setDataForKey($0, key, isDataHolder: false) }
      }
      count += didSet ? 1 : 0
    }
    return count
  }

  /// Copies of every key, in the order of their records in the file, for the operations that
  /// rewrite every key and so cannot keep pointing into the file.
  func keysInRecordOrder() -> [StoreKey] {
    if self.crypter != nil {
      var keys = [StoreKey]()
      keys.reserveCapacity(self.dicCrypt.count)
      for slot in self.dicCrypt.slotsInRecordOrder() {
        keys.append(StoreKey(self.dicCrypt.key(at: slot)))
      }
      return keys
    }
    guard let base = self.dataBase else { return [] }
    var keys = [StoreKey]()
    keys.reserveCapacity(self.dic.count)
    for slot in self.dic.slotsInRecordOrder() {
      keys.append(StoreKey(RecordIndex.key(at: self.dic.location(at: slot), in: base)))
    }
    return keys
  }
}
