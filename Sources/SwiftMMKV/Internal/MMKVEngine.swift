/// An implementation of MMKV's core: the C++ core this package vendors, or the Swift core that is
/// replacing it.
///
/// An engine is one open instance of a store. Every read and write here is a single operation on
/// that instance; nothing notifies listeners, which is left to ``MMKVStore``. An engine reports a
/// change it notices in the store's file, made by another process or another copy of MMKV, with
/// ``MMKVStoreState/markExternalChange(instance:_:)`` or
/// ``MMKVStoreState/markExternalChange(id:)`` while it holds its locks.
protocol MMKVEngine: Sendable {
  /// Identifies the underlying instance. Two engines over the same instance have the same value,
  /// so that every ``MMKVStore`` over it shares one ``MMKVStoreState``.
  var instance: UInt { get }

  /// Which core this is.
  var kind: MMKVConfiguration.Engine { get }

  /// Closes the instance, so that the next open of its directory and identifier makes a new one,
  /// and releases its memory and its files. The caller must make sure that nothing else is
  /// using the instance, or will.
  func close()

  // MARK: Reads

  func bool(forKey key: String) -> Bool?
  func int32(forKey key: String) -> Int32?
  func uint32(forKey key: String) -> UInt32?
  func int64(forKey key: String) -> Int64?
  func uint64(forKey key: String) -> UInt64?
  func float(forKey key: String) -> Float?
  func double(forKey key: String) -> Double?
  func string(forKey key: String) -> String?
  func strings(forKey key: String) -> [String]?

  /// Copies the bytes or string stored under `key` to the start of `buffer`, if they fit.
  /// Nothing is copied in part.
  ///
  /// - Returns: The number of bytes the value has, whether or not they fit, or `nil` if the key
  ///   has no such value.
  func copyBytes(forKey key: String, into buffer: UnsafeMutableRawBufferPointer) -> Int?

  /// Calls `body` with the bytes stored under `key`, which are only valid during the call.
  ///
  /// - Returns: The result of `body`, or `nil` if the key has no value.
  func withBytes<R, E: Error>(
    forKey key: String,
    _ body: (RawSpan) throws(E) -> R
  ) throws(E) -> R?

  // MARK: Writes

  // Each returns whether the value was stored. An `expiresInSeconds` of zero never expires.

  func set(_ value: Bool, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: Int32, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: UInt32, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: Int64, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: UInt64, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: Float, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: Double, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: String, forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(_ value: [String], forKey key: String, expiresInSeconds: UInt32) -> Bool
  func set(bytes: RawSpan, forKey key: String, expiresInSeconds: UInt32) -> Bool

  // MARK: Keys

  var count: Int { get }
  var keys: Set<String> { get }
  func contains(_ key: String) -> Bool

  // MARK: Removal

  func remove(_ key: String) -> Bool
  func remove(_ keys: [String])
  func removeAll(keepingCapacity: Bool)

  // MARK: Import

  /// Copies every key and value of `source`, an engine of the same kind, into this one.
  ///
  /// - Returns: The number of keys copied.
  func importAll(from source: any MMKVEngine) -> Int

  // MARK: Locking and maintenance

  /// Takes the instance's lock, which is recursive on the thread that holds it, and for a
  /// multi-process store also excludes other processes and other copies of MMKV.
  func lock()
  func unlock()

  /// The size of the store's file in bytes.
  var totalSize: Int { get }

  /// The number of bytes of the store's file that hold data.
  var actualSize: Int { get }

  func checkContentChanged()

  /// Path of this store's `.crc` metadata file for cross-process watching, or `nil` if the
  /// engine does not support automatic external change watching (or the store is single-process).
  var externalChangeMetaFilePath: String? { get }

  /// Checks mapped metadata without taking the file lock, and if it differs reloads within the
  /// same in-process lock. Returns whether a reload check ran.
  @discardableResult
  func checkContentChangedIfNeeded(blocking: Bool) -> Bool

  /// Starts reporting which keys another process changes, where the engine can tell. Only the
  /// Swift engine can, and only for a multi-process store. Until this is called, and for any
  /// change an engine cannot tell the keys of, it reports a change to any key.
  ///
  /// - Parameter loading: Whether to load the store now, which takes its file lock, so that the
  ///   next change can be told. Otherwise it is loaded with the next operation.
  func trackChangedKeys(loading: Bool)

  func trim()
  func sync()

  /// Lets go of the in-memory copy of the store's contents and of its mapping of the file. The
  /// next operation loads the file again.
  func clearMemoryCache()

  /// Whether the store's file records when each key expires.
  var isExpiryEnabled: Bool { get }

  /// Rewrites the store's file without its expiries, keeping every key the engine holds.
  ///
  /// - Returns: Whether the file was rewritten, or had no expiries to begin with.
  func disableExpiry() -> Bool

  /// Re-encrypts the store with `encryption`, which has already been validated, or decrypts it
  /// when `encryption` is `nil`.
  ///
  /// - Returns: Whether the store was re-encrypted.
  func rekey(_ encryption: MMKVConfiguration.Encryption?) -> Bool
}

/// Concrete wrapper over the two engines so hot-path operations avoid existential dispatch.
enum EngineHandle: MMKVEngine, Sendable {
  case cxx(CxxEngine)
  case swift(SwiftEngine)

  @inline(__always)
  var instance: UInt {
    switch self {
    case .cxx(let engine): engine.instance
    case .swift(let engine): engine.instance
    }
  }

  @inline(__always)
  var kind: MMKVConfiguration.Engine {
    switch self {
    case .cxx: .cxx
    case .swift: .swift
    }
  }

  func close() {
    switch self {
    case .cxx(let engine): engine.close()
    case .swift(let engine): engine.close()
    }
  }

  @inline(__always)
  func bool(forKey key: String) -> Bool? {
    switch self {
    case .cxx(let engine): engine.bool(forKey: key)
    case .swift(let engine): engine.bool(forKey: key)
    }
  }

  @inline(__always)
  func int32(forKey key: String) -> Int32? {
    switch self {
    case .cxx(let engine): engine.int32(forKey: key)
    case .swift(let engine): engine.int32(forKey: key)
    }
  }

  @inline(__always)
  func uint32(forKey key: String) -> UInt32? {
    switch self {
    case .cxx(let engine): engine.uint32(forKey: key)
    case .swift(let engine): engine.uint32(forKey: key)
    }
  }

  @inline(__always)
  func int64(forKey key: String) -> Int64? {
    switch self {
    case .cxx(let engine): engine.int64(forKey: key)
    case .swift(let engine): engine.int64(forKey: key)
    }
  }

  @inline(__always)
  func uint64(forKey key: String) -> UInt64? {
    switch self {
    case .cxx(let engine): engine.uint64(forKey: key)
    case .swift(let engine): engine.uint64(forKey: key)
    }
  }

  @inline(__always)
  func float(forKey key: String) -> Float? {
    switch self {
    case .cxx(let engine): engine.float(forKey: key)
    case .swift(let engine): engine.float(forKey: key)
    }
  }

  @inline(__always)
  func double(forKey key: String) -> Double? {
    switch self {
    case .cxx(let engine): engine.double(forKey: key)
    case .swift(let engine): engine.double(forKey: key)
    }
  }

  @inline(__always)
  func string(forKey key: String) -> String? {
    switch self {
    case .cxx(let engine): engine.string(forKey: key)
    case .swift(let engine): engine.string(forKey: key)
    }
  }

  @inline(__always)
  func strings(forKey key: String) -> [String]? {
    switch self {
    case .cxx(let engine): engine.strings(forKey: key)
    case .swift(let engine): engine.strings(forKey: key)
    }
  }

  @inline(__always)
  func copyBytes(forKey key: String, into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    switch self {
    case .cxx(let engine): engine.copyBytes(forKey: key, into: buffer)
    case .swift(let engine): engine.copyBytes(forKey: key, into: buffer)
    }
  }

  @inline(__always)
  func withBytes<R, E: Error>(
    forKey key: String,
    _ body: (RawSpan) throws(E) -> R
  ) throws(E) -> R? {
    switch self {
    case .cxx(let engine): try engine.withBytes(forKey: key, body)
    case .swift(let engine): try engine.withBytes(forKey: key, body)
    }
  }

  @inline(__always)
  func set(_ value: Bool, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: Int32, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: UInt32, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: Int64, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: UInt64, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: Float, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: Double, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: String, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(_ value: [String], forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine): engine.set(value, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  func set(bytes: RawSpan, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    switch self {
    case .cxx(let engine): engine.set(bytes: bytes, forKey: key, expiresInSeconds: expiresInSeconds)
    case .swift(let engine):
      engine.set(bytes: bytes, forKey: key, expiresInSeconds: expiresInSeconds)
    }
  }

  @inline(__always)
  var count: Int {
    switch self {
    case .cxx(let engine): engine.count
    case .swift(let engine): engine.count
    }
  }

  @inline(__always)
  var keys: Set<String> {
    switch self {
    case .cxx(let engine): engine.keys
    case .swift(let engine): engine.keys
    }
  }

  @inline(__always)
  func contains(_ key: String) -> Bool {
    switch self {
    case .cxx(let engine): engine.contains(key)
    case .swift(let engine): engine.contains(key)
    }
  }

  @inline(__always)
  func remove(_ key: String) -> Bool {
    switch self {
    case .cxx(let engine): engine.remove(key)
    case .swift(let engine): engine.remove(key)
    }
  }

  func remove(_ keys: [String]) {
    switch self {
    case .cxx(let engine): engine.remove(keys)
    case .swift(let engine): engine.remove(keys)
    }
  }

  func removeAll(keepingCapacity: Bool) {
    switch self {
    case .cxx(let engine): engine.removeAll(keepingCapacity: keepingCapacity)
    case .swift(let engine): engine.removeAll(keepingCapacity: keepingCapacity)
    }
  }

  func importAll(from source: any MMKVEngine) -> Int {
    let unwrapped: any MMKVEngine =
      if let handle = source as? EngineHandle {
        switch handle {
        case .cxx(let engine): engine
        case .swift(let engine): engine
        }
      } else {
        source
      }
    switch self {
    case .cxx(let engine): return engine.importAll(from: unwrapped)
    case .swift(let engine): return engine.importAll(from: unwrapped)
    }
  }

  @inline(__always)
  func lock() {
    switch self {
    case .cxx(let engine): engine.lock()
    case .swift(let engine): engine.lock()
    }
  }

  @inline(__always)
  func unlock() {
    switch self {
    case .cxx(let engine): engine.unlock()
    case .swift(let engine): engine.unlock()
    }
  }

  var totalSize: Int {
    switch self {
    case .cxx(let engine): engine.totalSize
    case .swift(let engine): engine.totalSize
    }
  }

  var actualSize: Int {
    switch self {
    case .cxx(let engine): engine.actualSize
    case .swift(let engine): engine.actualSize
    }
  }

  func checkContentChanged() {
    switch self {
    case .cxx(let engine): engine.checkContentChanged()
    case .swift(let engine): engine.checkContentChanged()
    }
  }

  var externalChangeMetaFilePath: String? {
    switch self {
    case .cxx(let engine): engine.externalChangeMetaFilePath
    case .swift(let engine): engine.externalChangeMetaFilePath
    }
  }

  @discardableResult
  func checkContentChangedIfNeeded(blocking: Bool) -> Bool {
    switch self {
    case .cxx(let engine): engine.checkContentChangedIfNeeded(blocking: blocking)
    case .swift(let engine): engine.checkContentChangedIfNeeded(blocking: blocking)
    }
  }

  func trackChangedKeys(loading: Bool) {
    switch self {
    case .cxx(let engine): engine.trackChangedKeys(loading: loading)
    case .swift(let engine): engine.trackChangedKeys(loading: loading)
    }
  }

  func trim() {
    switch self {
    case .cxx(let engine): engine.trim()
    case .swift(let engine): engine.trim()
    }
  }

  func sync() {
    switch self {
    case .cxx(let engine): engine.sync()
    case .swift(let engine): engine.sync()
    }
  }

  func clearMemoryCache() {
    switch self {
    case .cxx(let engine): engine.clearMemoryCache()
    case .swift(let engine): engine.clearMemoryCache()
    }
  }

  var isExpiryEnabled: Bool {
    switch self {
    case .cxx(let engine): engine.isExpiryEnabled
    case .swift(let engine): engine.isExpiryEnabled
    }
  }

  func disableExpiry() -> Bool {
    switch self {
    case .cxx(let engine): engine.disableExpiry()
    case .swift(let engine): engine.disableExpiry()
    }
  }

  func rekey(_ encryption: MMKVConfiguration.Encryption?) -> Bool {
    switch self {
    case .cxx(let engine): engine.rekey(encryption)
    case .swift(let engine): engine.rekey(encryption)
    }
  }
}

extension MMKVConfiguration.Encryption {
  /// The raw key bytes.
  var key: [UInt8] {
    switch self {
    case .aes128(let key), .aes256(let key): key
    }
  }

  /// Whether this is AES-256 rather than AES-128.
  var isAES256: Bool {
    if case .aes256 = self { true } else { false }
  }

  /// Whether the key has a length its cipher accepts. MMKV pads a shorter key with zeros.
  var isValid: Bool {
    switch self {
    case .aes128(let key): (1...16).contains(key.count)
    case .aes256(let key): (1...32).contains(key.count)
    }
  }
}
