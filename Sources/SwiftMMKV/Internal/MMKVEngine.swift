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

  /// Identifying information for watching this store's files across processes, or `nil` if the
  /// engine does not support automatic external change watching (or the store is single-process).
  var externalChangeTarget: ExternalChangeTarget? { get }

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
