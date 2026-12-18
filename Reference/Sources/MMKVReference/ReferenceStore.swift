import CMMKVReference

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Android)
  import Android
#elseif canImport(Musl)
  import Musl
#endif

/// A store of MMKV's own C++ core, reached through the C interface in `CMMKVReference.h`.
///
/// It does what the core does and nothing more: no listeners, no suspension, no typed keys. The
/// tests and benchmarks that hold the library to the core use it as the other side of a
/// comparison.
///
/// Every open of the same directory and identifier in a process shares one instance of the
/// core, which lives until ``close()``.
public final class ReferenceStore: Sendable {
  public enum Encryption: Sendable, Hashable {
    case aes128(key: [UInt8])
    case aes256(key: [UInt8])

    public static func aes128(key: String) -> Self { .aes128(key: Array(key.utf8)) }
    public static func aes256(key: String) -> Self { .aes256(key: Array(key.utf8)) }

    fileprivate var key: [UInt8] {
      switch self {
      case .aes128(let key), .aes256(let key): key
      }
    }
  }

  public struct Configuration: Sendable {
    public var id: String
    public var directory: String
    public var isMultiProcess = false
    public var isReadOnly = false
    public var encryption: Encryption?
    public var expectedCapacity = 0
    public var recoverOnError = false
    public var compareBeforeSet = false
    /// The largest key-value pair the store accepts, in bytes, or zero for no limit.
    public var itemSizeLimit = 0

    public init(id: String, directory: String) {
      self.id = id
      self.directory = directory
    }
  }

  public struct OpenError: Error, CustomStringConvertible {
    public let id: String
    public let directory: String

    public var description: String {
      "The C++ core could not open the store [\(self.id)] in [\(self.directory)]."
    }
  }

  private nonisolated(unsafe) let handle: OpaquePointer
  public let id: String

  public init(_ configuration: Configuration) throws(OpenError) {
    Self.installContentChangedCallback
    guard let handle = configuration.withCConfiguration({ mmkv_open(&$0) }) else {
      throw OpenError(id: configuration.id, directory: configuration.directory)
    }
    self.handle = handle
    self.id = configuration.id
  }

  public convenience init(
    id: String,
    directory: String,
    isMultiProcess: Bool = false,
    encryption: Encryption? = nil
  ) throws(OpenError) {
    var configuration = Configuration(id: id, directory: directory)
    configuration.isMultiProcess = isMultiProcess
    configuration.encryption = encryption
    try self.init(configuration)
  }

  /// Frees the core's instance, so that the next open of its directory and identifier makes a
  /// new one. Nothing may use this store, or another over the same instance, afterwards.
  public func close() {
    mmkv_close(self.handle)
  }
}

// MARK: - Reads

extension ReferenceStore {
  public func bool(forKey key: String) -> Bool? {
    self.scalar(false, forKey: key, mmkv_get_bool)
  }

  public func int32(forKey key: String) -> Int32? {
    self.scalar(0, forKey: key, mmkv_get_int32)
  }

  public func uint32(forKey key: String) -> UInt32? {
    self.scalar(0, forKey: key, mmkv_get_uint32)
  }

  public func int64(forKey key: String) -> Int64? {
    self.scalar(0, forKey: key, mmkv_get_int64)
  }

  public func uint64(forKey key: String) -> UInt64? {
    self.scalar(0, forKey: key, mmkv_get_uint64)
  }

  public func float(forKey key: String) -> Float? {
    self.scalar(0, forKey: key, mmkv_get_float)
  }

  public func double(forKey key: String) -> Double? {
    self.scalar(0, forKey: key, mmkv_get_double)
  }

  /// Reads a fixed-size value with `get`, which writes it over `initial` when the key has one.
  @inline(__always)
  private func scalar<T>(
    _ initial: T,
    forKey key: String,
    _ get: (OpaquePointer, mmkv_bytes, UnsafeMutablePointer<T>) -> Bool
  ) -> T? {
    var value = initial
    return key.withMMKVBytes { get(self.handle, $0, &value) } ? value : nil
  }

  public func string(forKey key: String) -> String? {
    key.withMMKVBytes { key in
      withCallbackBytes { context, callback in
        mmkv_get_string(self.handle, key, context, callback)
      } _: { buffer in
        String(decoding: buffer, as: UTF8.self)
      }
    }
  }

  public func strings(forKey key: String) -> [String]? {
    var strings = [String]()
    let hasValue = key.withMMKVBytes { key in
      forEachCallbackBytes { context, callback in
        mmkv_get_strings(self.handle, key, context, callback)
      } _: { buffer in
        strings.append(String(decoding: buffer, as: UTF8.self))
      }
    }
    return hasValue ? strings : nil
  }

  public func bytes(forKey key: String) -> [UInt8]? {
    key.withMMKVBytes { key in
      withCallbackBytes { context, callback in
        mmkv_get_bytes(self.handle, key, context, callback)
      } _: { buffer in
        Array(buffer)
      }
    }
  }
}

// MARK: - Writes

// Each returns whether the value was stored. An `expiresInSeconds` of zero never expires.

extension ReferenceStore {
  @discardableResult
  public func set(_ value: Bool, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_bool(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: Int32, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_int32(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: UInt32, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_uint32(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: Int64, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_int64(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: UInt64, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_uint64(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: Float, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_float(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: Double, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    key.withMMKVBytes { mmkv_set_double(self.handle, $0, value, expiresInSeconds) }
  }

  @discardableResult
  public func set(_ value: String, forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    value.withMMKVBytes { value in
      key.withMMKVBytes { mmkv_set_string(self.handle, $0, value, expiresInSeconds) }
    }
  }

  @discardableResult
  public func set(_ value: [String], forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    value.withMMKVBytes { values in
      key.withMMKVBytes {
        mmkv_set_strings(self.handle, $0, values.baseAddress, values.count, expiresInSeconds)
      }
    }
  }

  @discardableResult
  public func set(bytes: [UInt8], forKey key: String, expiresInSeconds: UInt32 = 0) -> Bool {
    bytes.withUnsafeBytes { buffer in
      key.withMMKVBytes {
        mmkv_set_bytes(
          self.handle,
          $0,
          mmkv_bytes(bytes: buffer.baseAddress, count: buffer.count),
          expiresInSeconds
        )
      }
    }
  }
}

// MARK: - Keys

extension ReferenceStore {
  public var count: Int {
    mmkv_count(self.handle)
  }

  public var keys: Set<String> {
    var keys = Set<String>()
    _ = forEachCallbackBytes { context, callback in
      mmkv_keys(self.handle, context, callback)
      return true
    } _: { buffer in
      keys.insert(String(decoding: buffer, as: UTF8.self))
    }
    return keys
  }

  public func contains(_ key: String) -> Bool {
    key.withMMKVBytes { mmkv_contains(self.handle, $0) }
  }

  @discardableResult
  public func remove(_ key: String) -> Bool {
    key.withMMKVBytes { mmkv_remove(self.handle, $0) }
  }

  public func remove(_ keys: [String]) {
    keys.withMMKVBytes { keys in
      _ = mmkv_remove_many(self.handle, keys.baseAddress, keys.count)
    }
  }

  public func removeAll(keepingCapacity: Bool = false) {
    mmkv_remove_all(self.handle, keepingCapacity)
  }

  /// Copies every key and value of `source` into this store.
  ///
  /// - Returns: The number of keys copied.
  @discardableResult
  public func importAll(from source: ReferenceStore) -> Int {
    mmkv_import(self.handle, source.handle)
  }
}

// MARK: - Locking and maintenance

extension ReferenceStore {
  /// Runs `body` with the instance's lock held, which for a multi-process store also excludes
  /// other processes and the library's stores over the same files.
  public func withLock<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
    mmkv_lock(self.handle)
    defer { mmkv_unlock(self.handle) }
    return try body()
  }

  public func lock() {
    mmkv_lock(self.handle)
  }

  public func unlock() {
    mmkv_unlock(self.handle)
  }

  /// The size of the store's file in bytes.
  public var totalSize: Int {
    mmkv_total_size(self.handle)
  }

  /// The number of bytes of the store's file that hold data.
  public var actualSize: Int {
    mmkv_actual_size(self.handle)
  }

  public func checkContentChanged() {
    mmkv_check_content_changed(self.handle)
  }

  public func trim() {
    mmkv_trim(self.handle)
  }

  public func sync() {
    mmkv_sync(self.handle)
  }

  public func clearMemoryCache() {
    mmkv_clear_memory_cache(self.handle)
  }

  public var isExpiryEnabled: Bool {
    mmkv_is_expiry_enabled(self.handle)
  }

  @discardableResult
  public func disableExpiry() -> Bool {
    mmkv_disable_expiry(self.handle)
  }

  /// Re-encrypts the store, or decrypts it when `encryption` is `nil`.
  @discardableResult
  public func rekey(_ encryption: Encryption?) -> Bool {
    (encryption?.key ?? [])
      .withUnsafeBytes { key in
        mmkv_rekey(
          self.handle,
          encryption.cValue,
          mmkv_bytes(bytes: key.baseAddress, count: key.count)
        )
      }
  }
}

// MARK: - Stores on disk

extension ReferenceStore {
  /// Whether both files of the store with this identifier exist.
  public static func storageExists(id: String, directory: String) -> Bool {
    id.withMMKVBytes { id in directory.withMMKVBytes { mmkv_storage_exists(id, $0) } }
  }

  /// Deletes the files of the store with this identifier, which must not be open.
  ///
  /// - Returns: Whether there were any.
  @discardableResult
  public static func removeStorage(id: String, directory: String) -> Bool {
    id.withMMKVBytes { id in directory.withMMKVBytes { mmkv_remove_storage(id, $0) } }
  }
}

// MARK: - Content changes

extension ReferenceStore {
  private final class ContentChanges: @unchecked Sendable {
    private var lock = pthread_mutex_t()
    private var counts = [String: Int]()

    init() {
      pthread_mutex_init(&self.lock, nil)
    }

    func add(_ id: String) {
      pthread_mutex_lock(&self.lock)
      self.counts[id, default: 0] += 1
      pthread_mutex_unlock(&self.lock)
    }

    func count(_ id: String) -> Int {
      pthread_mutex_lock(&self.lock)
      defer { pthread_mutex_unlock(&self.lock) }
      return self.counts[id] ?? 0
    }
  }

  private static let contentChanges = ContentChanges()

  // The core reports a change by store identifier alone.
  private static let installContentChangedCallback: Void = {
    mmkv_set_content_changed_callback { id in
      ReferenceStore.contentChanges.add(String(decoding: UnsafeRawBufferPointer(id), as: UTF8.self))
    }
  }()

  /// How many times the core has noticed that another process, or another copy of MMKV in this
  /// one, changed the files of a store with this store's identifier.
  public var contentChangeCount: Int {
    Self.contentChanges.count(self.id)
  }
}

// MARK: - C configuration

extension ReferenceStore.Encryption? {
  fileprivate var cValue: Int32 {
    switch self {
    case nil: Int32(MMKV_ENCRYPTION_NONE)
    case .aes128: Int32(MMKV_ENCRYPTION_AES128)
    case .aes256: Int32(MMKV_ENCRYPTION_AES256)
    }
  }
}

extension ReferenceStore.Configuration {
  fileprivate func withCConfiguration<R>(_ body: (inout mmkv_configuration) -> R) -> R {
    self.id.withMMKVBytes { id in
      self.directory.withMMKVBytes { rootDirectory in
        (self.encryption?.key ?? [])
          .withUnsafeBytes { key in
            var configuration = mmkv_configuration(
              id: id,
              root_directory: rootDirectory,
              multi_process: self.isMultiProcess,
              read_only: self.isReadOnly,
              encryption: self.encryption.cValue,
              encryption_key: mmkv_bytes(bytes: key.baseAddress, count: key.count),
              expected_capacity: Swift.max(self.expectedCapacity, 0),
              recover_on_error: self.recoverOnError,
              compare_before_set: self.compareBeforeSet,
              item_size_limit: UInt32(clamping: self.itemSizeLimit)
            )
            return body(&configuration)
          }
      }
    }
  }
}
