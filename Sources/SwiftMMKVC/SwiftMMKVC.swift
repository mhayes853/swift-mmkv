import CSwiftMMKV
import SwiftMMKV

// The implementation of `swiftmmkv.h`. The compiler checks every function here against its
// declaration in the header, which is also where each one is documented.

@c @implementation
public func swiftmmkv_abi_version() -> UInt32 {
  UInt32(SWIFTMMKV_ABI_VERSION)
}

// MARK: - Handles

// Every opaque type of the header is a pointer to a retained Swift object. C sees them as
// distinct types, but Swift imports each as `OpaquePointer`, so the functions here name the
// class they expect.

extension OpaquePointer {
  /// A handle that owns a reference to `object`, to be given up with ``release(as:)``.
  fileprivate init(retaining object: some AnyObject) {
    self.init(Unmanaged.passRetained(object).toOpaque())
  }

  /// The object behind a handle, which the handle goes on owning.
  fileprivate func object<T: AnyObject>(_ type: T.Type) -> T {
    Unmanaged<T>.fromOpaque(UnsafeRawPointer(self)).takeUnretainedValue()
  }

  /// Gives up the reference a handle owns, after which the handle is invalid.
  fileprivate func release<T: AnyObject>(as type: T.Type) {
    Unmanaged<T>.fromOpaque(UnsafeRawPointer(self)).release()
  }

  /// The store behind a `swiftmmkv_store`.
  fileprivate var store: MMKVStore {
    self.object(MMKVStore.self)
  }
}

// MARK: - Arguments

extension MMKVDirectory {
  fileprivate init(_ path: UnsafePointer<CChar>) {
    self.init(path: String(cString: path))
  }
}

extension MMKVStore.ID {
  fileprivate init(_ id: UnsafePointer<CChar>) {
    self.init(rawValue: String(cString: id))
  }
}

/// The strings of a packed list: each is followed by a NUL, and `size` counts every byte.
private func makeStrings(_ strings: UnsafePointer<CChar>?, _ size: Int) -> [String] {
  var rest = UnsafeRawBufferPointer(start: strings, count: strings == nil ? 0 : size)[...]
  var result = [String]()
  while !rest.isEmpty {
    let end = rest.firstIndex(of: 0) ?? rest.endIndex
    result.append(String(decoding: rest[..<end], as: UTF8.self))
    rest = rest[min(end + 1, rest.endIndex)...]
  }
  return result
}

private func makeMode(_ mode: swiftmmkv_mode) -> MMKVConfiguration.Mode? {
  switch mode {
  case SWIFTMMKV_MODE_SINGLE_PROCESS: .singleProcess
  case SWIFTMMKV_MODE_MULTI_PROCESS: .multiProcess
  default: nil
  }
}

private func makeRecovery(_ recovery: swiftmmkv_recovery) -> MMKVConfiguration.Recovery? {
  switch recovery {
  case SWIFTMMKV_RECOVERY_DISCARD: .discard
  case SWIFTMMKV_RECOVERY_RECOVER: .recover
  default: nil
  }
}

private func makeFileProtection(
  _ protection: swiftmmkv_file_protection
) -> MMKVConfiguration.FileProtection? {
  switch protection {
  case SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION:
    .completeUntilFirstUserAuthentication
  case SWIFTMMKV_FILE_PROTECTION_NONE: MMKVConfiguration.FileProtection.none
  case SWIFTMMKV_FILE_PROTECTION_UNCHANGED: .unchanged
  default: nil
  }
}

/// The cipher and key of a C call, or `nil` if `encryption` is not one of its constants.
///
/// A key of the wrong length is let through, for the store to turn down.
private func makeEncryption(
  _ encryption: swiftmmkv_encryption,
  _ key: UnsafeRawPointer?,
  _ keyCount: Int
) -> MMKVConfiguration.Encryption?? {
  let key = [UInt8](UnsafeRawBufferPointer(start: key, count: key == nil ? 0 : keyCount))
  return switch encryption {
  case SWIFTMMKV_ENCRYPTION_NONE: .some(nil)
  case SWIFTMMKV_ENCRYPTION_AES128: .aes128(key: key)
  case SWIFTMMKV_ENCRYPTION_AES256: .aes256(key: key)
  default: nil
  }
}

// MARK: - Expiry

// A `swiftmmkv_expiry` holds one of the cases below in its top four bits, and a number of
// seconds in the sixty under them. Zero is the store's default, as the header promises.

private enum ExpiryCase: UInt64 {
  case never = 1
  case after = 2
  case at = 3
}

private let expirySecondsBits: UInt64 = 60

/// An expiry with `seconds` rounded up to a whole one, or one that is no expiry at all if
/// `seconds` is not a number.
private func makeExpiry(_ expiryCase: ExpiryCase, _ seconds: Double = 0) -> swiftmmkv_expiry {
  guard !seconds.isNaN else { return .max }
  // More seconds than fit are more than MMKV can record either way.
  let limit = Double(Int64(1) << (expirySecondsBits - 2))
  let whole = Int64(min(max(seconds.rounded(.up), -limit), limit))
  return expiryCase.rawValue << expirySecondsBits
    | UInt64(bitPattern: whole) & (1 << expirySecondsBits - 1)
}

/// What a C expiry stands for.
///
/// - Returns: The expiry, an inner `nil` for the store's default, or an outer one if no
///   function of the interface made `expiry`.
private func makeExpiry(_ expiry: swiftmmkv_expiry) -> MMKVExpiry?? {
  guard expiry != SWIFTMMKV_EXPIRY_DEFAULT else { return .some(nil) }
  // Shifting up and back down again extends the sign of the seconds.
  let unused = UInt64(64) - expirySecondsBits
  let seconds = Int64(bitPattern: expiry << unused) >> Int64(unused)
  return switch ExpiryCase(rawValue: expiry >> expirySecondsBits) {
  case .never: seconds == 0 ? MMKVExpiry.never : nil
  case .after: .after(.seconds(seconds))
  case .at: .at(secondsSince1970: seconds)
  case nil: nil
  }
}

@c @implementation
public func swiftmmkv_expiry_never() -> swiftmmkv_expiry {
  makeExpiry(.never)
}

@c @implementation
public func swiftmmkv_expiry_after(_ seconds: Double) -> swiftmmkv_expiry {
  makeExpiry(.after, seconds)
}

@c @implementation
public func swiftmmkv_expiry_at(_ secondsSince1970: Double) -> swiftmmkv_expiry {
  makeExpiry(.at, secondsSince1970)
}

// MARK: - External Changes

// A `swiftmmkv_external_changes` holds one of the cases below in its top four bits, and a
// polling interval in nanoseconds in the sixty under them. Zero is `.default`, as the header
// promises.

private enum ExternalChangesCase: UInt64 {
  case notificationsOnly = 1
  case manual = 2
  case polling = 3
  case pollingWithNotifications = 4
}

private let externalChangesPayloadBits: UInt64 = 60
private let externalChangesMaxNanoseconds: UInt64 = (1 << externalChangesPayloadBits) - 1
private let externalChangesMinNanoseconds: UInt64 = 1_000_000  // 1 ms

private func makeExternalChanges(
  _ value: swiftmmkv_external_changes
) -> MMKVConfiguration.ExternalChanges? {
  guard value != SWIFTMMKV_EXTERNAL_CHANGES_DEFAULT else { return .default }
  let tag = value >> externalChangesPayloadBits
  let payload = value & externalChangesMaxNanoseconds
  return switch ExternalChangesCase(rawValue: tag) {
  case .notificationsOnly:
    payload == 0 ? .notificationsOnly : nil
  case .manual:
    payload == 0 ? .manual : nil
  case .polling:
    payload >= externalChangesMinNanoseconds
      ? .polling(every: .nanoseconds(Int64(payload)), notifications: false) : nil
  case .pollingWithNotifications:
    payload >= externalChangesMinNanoseconds
      ? .polling(every: .nanoseconds(Int64(payload)), notifications: true) : nil
  case nil:
    nil
  }
}

@c @implementation
public func swiftmmkv_external_changes_notifications_only() -> swiftmmkv_external_changes {
  ExternalChangesCase.notificationsOnly.rawValue << externalChangesPayloadBits
}

@c @implementation
public func swiftmmkv_external_changes_polling(
  _ intervalSeconds: Double,
  _ notifications: Bool
) -> swiftmmkv_external_changes {
  guard intervalSeconds.isFinite, intervalSeconds > 0 else { return .max }
  let scaled = intervalSeconds * 1_000_000_000
  let nanoseconds: UInt64
  if scaled >= Double(externalChangesMaxNanoseconds) {
    nanoseconds = externalChangesMaxNanoseconds
  } else {
    nanoseconds = max(UInt64(scaled.rounded(.up)), externalChangesMinNanoseconds)
  }
  let tag: ExternalChangesCase = notifications ? .pollingWithNotifications : .polling
  return tag.rawValue << externalChangesPayloadBits | nanoseconds
}

@c @implementation
public func swiftmmkv_external_changes_manual() -> swiftmmkv_external_changes {
  ExternalChangesCase.manual.rawValue << externalChangesPayloadBits
}

// MARK: - Buffers

/// Copies `strings` into a caller's buffer as a packed list, if all of it fits, and reports its
/// size in bytes and the number of strings either way.
private func pack(
  _ strings: some Collection<String>,
  into buffer: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ outSize: UnsafeMutablePointer<Int>,
  _ outCount: UnsafeMutablePointer<Int>
) {
  let size = strings.reduce(0) { $0 + $1.utf8.count + 1 }
  outSize.pointee = size
  outCount.pointee = strings.count
  guard let buffer, size <= capacity else { return }
  var offset = 0
  for var string in strings {
    string.withUTF8 { utf8 in
      UnsafeMutableRawBufferPointer(start: buffer + offset, count: utf8.count)
        .copyMemory(from: UnsafeRawBufferPointer(utf8))
      buffer[offset + utf8.count] = 0
      offset += utf8.count + 1
    }
  }
}

// MARK: - Status

/// Runs `body`, and reports what it throws as a status. What it returns goes to `output`.
private func status<T>(
  storingInto output: UnsafeMutablePointer<T>? = nil,
  of body: () throws(MMKVError) -> T
) -> swiftmmkv_status {
  do throws(MMKVError) {
    let value = try body()
    output?.pointee = value
    return SWIFTMMKV_OK
  } catch {
    return switch error.code {
    case .openFailed: SWIFTMMKV_OPEN_FAILED
    case .invalidEncryptionKey: SWIFTMMKV_INVALID_ENCRYPTION_KEY
    case .rekeyFailed: SWIFTMMKV_REKEY_FAILED
    case .appGroupContainerUnavailable: SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE
    case .writeFailed: SWIFTMMKV_WRITE_FAILED
    case .storeIsOpen: SWIFTMMKV_STORE_IS_OPEN
    case .storesAreOpen: SWIFTMMKV_STORES_ARE_OPEN
    case .directoryUnreadable: SWIFTMMKV_DIRECTORY_UNREADABLE
    case .backupFailed: SWIFTMMKV_BACKUP_FAILED
    case .restoreFailed: SWIFTMMKV_RESTORE_FAILED
    case .storesNotBackedUp: SWIFTMMKV_STORES_NOT_BACKED_UP
    case .storesNotRestored: SWIFTMMKV_STORES_NOT_RESTORED
    case .backupInvalid: SWIFTMMKV_BACKUP_INVALID
    case .backupIsStoreDirectory: SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY
    case .storeIsSuspended: SWIFTMMKV_STORE_IS_SUSPENDED
    case .disableExpiryFailed: SWIFTMMKV_DISABLE_EXPIRY_FAILED
    case .storeIsClosed: SWIFTMMKV_STORE_IS_CLOSED
    case .wrongEncryptionKey: SWIFTMMKV_WRONG_ENCRYPTION_KEY
    default: SWIFTMMKV_UNKNOWN_ERROR
    }
  }
}

@c @implementation
public func swiftmmkv_status_message(_ status: swiftmmkv_status) -> UnsafePointer<CChar> {
  let message: StaticString =
    switch status {
    case SWIFTMMKV_OK: "The operation succeeded."
    case SWIFTMMKV_OPEN_FAILED: "The store could not be opened."
    case SWIFTMMKV_INVALID_ENCRYPTION_KEY:
      "The encryption key is empty or longer than its cipher allows."
    case SWIFTMMKV_REKEY_FAILED: "The store could not be re-encrypted."
    case SWIFTMMKV_STORE_IS_OPEN: "The store is open in this process."
    case SWIFTMMKV_STORES_ARE_OPEN: "Some stores are open in this process."
    case SWIFTMMKV_DIRECTORY_UNREADABLE: "The directory's contents cannot be listed."
    case SWIFTMMKV_STORE_IS_SUSPENDED: "The store is suspended."
    case SWIFTMMKV_INVALID_ARGUMENT: "An argument is not a value this version knows."
    case SWIFTMMKV_BACKUP_FAILED: "The store's files could not be copied into the backup."
    case SWIFTMMKV_RESTORE_FAILED:
      "The store could not be overwritten with its copy in the backup."
    case SWIFTMMKV_STORES_NOT_BACKED_UP: "Some stores could not be copied into the backup."
    case SWIFTMMKV_STORES_NOT_RESTORED:
      "Some stores could not be overwritten with their copies in the backup."
    case SWIFTMMKV_BACKUP_INVALID: "The store's copy in the backup does not match its checksum."
    case SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY:
      "The backup directory is the directory the stores are in."
    case SWIFTMMKV_WRITE_FAILED: "The store did not accept a write."
    case SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE:
      "The app group has no container this process can reach."
    case SWIFTMMKV_DISABLE_EXPIRY_FAILED:
      "The store's file could not be rewritten without its expiries."
    case SWIFTMMKV_UNKNOWN_ERROR:
      "The operation failed in a way this version of the interface has no status for."
    case SWIFTMMKV_STORE_IS_CLOSED: "The store is closed."
    case SWIFTMMKV_WRONG_ENCRYPTION_KEY:
      "The store was written with another encryption key than the one it was opened with."
    default: "An unknown status."
    }
  // A static string's bytes are NUL-terminated and live for the rest of the process.
  return UnsafeRawPointer(message.utf8Start).assumingMemoryBound(to: CChar.self)
}

// MARK: - Configuration

/// The object behind a `swiftmmkv_configuration`.
private final class Configuration {
  var value: MMKVConfiguration

  /// The options that were last set to a value this version does not know. The setters return
  /// nothing, so these are reported when a store is opened.
  var unknownOptions = Set<PartialKeyPath<MMKVConfiguration>>()

  init(_ value: MMKVConfiguration) {
    self.value = value
  }

  /// Sets `option`, or marks it as unknown if `value` is `nil`.
  func set<V>(_ option: WritableKeyPath<MMKVConfiguration, V>, to value: V?) {
    if let value {
      self.value[keyPath: option] = value
      self.unknownOptions.remove(option)
    } else {
      self.unknownOptions.insert(option)
    }
  }
}

extension OpaquePointer {
  /// The configuration behind a `swiftmmkv_configuration`.
  fileprivate var configuration: Configuration {
    self.object(Configuration.self)
  }
}

@c @implementation
public func swiftmmkv_configuration_create(
  _ directory: UnsafePointer<CChar>,
  _ mode: swiftmmkv_mode
) -> OpaquePointer {
  let configuration = Configuration(
    MMKVConfiguration(directory: MMKVDirectory(directory), mode: .singleProcess)
  )
  configuration.set(\.mode, to: makeMode(mode))
  return OpaquePointer(retaining: configuration)
}

@c @implementation
public func swiftmmkv_configuration_create_temporary() -> OpaquePointer {
  OpaquePointer(retaining: Configuration(.temporary()))
}

@c @implementation
public func swiftmmkv_configuration_destroy(_ configuration: OpaquePointer?) {
  configuration?.release(as: Configuration.self)
}

@c @implementation
public func swiftmmkv_configuration_set_id(
  _ configuration: OpaquePointer,
  _ id: UnsafePointer<CChar>
) {
  configuration.configuration.value.id = MMKVStore.ID(id)
}

@c @implementation
public func swiftmmkv_configuration_set_directory(
  _ configuration: OpaquePointer,
  _ directory: UnsafePointer<CChar>
) {
  configuration.configuration.value.directory = MMKVDirectory(directory)
}

@c @implementation
public func swiftmmkv_configuration_directory(
  _ configuration: OpaquePointer,
  _ buffer: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ outLength: UnsafeMutablePointer<Int>
) {
  var path = configuration.configuration.value.directory.path
  path.withUTF8 { utf8 in
    outLength.pointee = utf8.count
    // The path is copied only with its terminator, so only if it is shorter than the buffer.
    guard let buffer, utf8.count < capacity else { return }
    UnsafeMutableRawBufferPointer(start: buffer, count: utf8.count)
      .copyMemory(from: UnsafeRawBufferPointer(utf8))
    buffer[utf8.count] = 0
  }
}

@c @implementation
public func swiftmmkv_configuration_set_mode(_ configuration: OpaquePointer, _ mode: swiftmmkv_mode)
{
  configuration.configuration.set(\.mode, to: makeMode(mode))
}

@c @implementation
public func swiftmmkv_configuration_set_read_only(_ configuration: OpaquePointer, _ readOnly: Bool)
{
  configuration.configuration.value.isReadOnly = readOnly
}

@c @implementation
public func swiftmmkv_configuration_set_encryption(
  _ configuration: OpaquePointer,
  _ encryption: swiftmmkv_encryption,
  _ key: UnsafeRawPointer?,
  _ keyCount: Int
) {
  configuration.configuration.set(\.encryption, to: makeEncryption(encryption, key, keyCount))
}

@c @implementation
public func swiftmmkv_configuration_set_expected_capacity(
  _ configuration: OpaquePointer,
  _ bytes: Int
) {
  configuration.configuration.value.expectedCapacity = bytes
}

@c @implementation
public func swiftmmkv_configuration_set_recovery(
  _ configuration: OpaquePointer,
  _ recovery: swiftmmkv_recovery
) {
  configuration.configuration.set(\.recovery, to: makeRecovery(recovery))
}

@c @implementation
public func swiftmmkv_configuration_set_file_protection(
  _ configuration: OpaquePointer,
  _ protection: swiftmmkv_file_protection
) {
  configuration.configuration.set(\.fileProtection, to: makeFileProtection(protection))
}

@c @implementation
public func swiftmmkv_configuration_set_compare_before_set(
  _ configuration: OpaquePointer,
  _ enabled: Bool
) {
  configuration.configuration.value.compareBeforeSet = enabled
}

@c @implementation
public func swiftmmkv_configuration_set_item_size_limit(
  _ configuration: OpaquePointer,
  _ bytes: Int
) {
  configuration.configuration.value.itemSizeLimit = bytes == 0 ? nil : bytes
}

@c @implementation
public func swiftmmkv_configuration_set_default_expiry(
  _ configuration: OpaquePointer,
  _ expiry: swiftmmkv_expiry
) {
  // The store's default is not an expiry that a store can have for its default.
  configuration.configuration.set(\.defaultExpiry, to: makeExpiry(expiry).flatMap { $0 })
}

@c @implementation
public func swiftmmkv_configuration_set_external_changes(
  _ configuration: OpaquePointer,
  _ externalChanges: swiftmmkv_external_changes
) {
  configuration.configuration.set(\.externalChanges, to: makeExternalChanges(externalChanges))
}

// MARK: - Stores

@c @implementation
public func swiftmmkv_store_open(
  _ configuration: OpaquePointer,
  _ outStore: UnsafeMutablePointer<OpaquePointer?>
) -> swiftmmkv_status {
  let configuration = configuration.configuration
  guard configuration.unknownOptions.isEmpty else { return SWIFTMMKV_INVALID_ARGUMENT }
  return status(storingInto: outStore) { () throws(MMKVError) in
    OpaquePointer(retaining: try MMKVStore(configuration.value))
  }
}

@c @implementation
public func swiftmmkv_store_destroy(_ store: OpaquePointer?) {
  store?.release(as: MMKVStore.self)
}

// MARK: - Writes

private func set(
  _ value: some MMKVValue,
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  guard let expiry = makeExpiry(expiry) else { return false }
  return store.store.set(value, forKey: String(cString: key), expiry: expiry)
}

@c @implementation
public func swiftmmkv_store_set_bool(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: Bool,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_int32(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: Int32,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_uint32(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: UInt32,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_int64(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: Int64,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_uint64(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: UInt64,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_float(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: Float,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_double(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: Double,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(value, store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_string(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ value: UnsafePointer<CChar>,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(String(cString: value), store, key, expiry)
}

@c @implementation
public func swiftmmkv_store_set_bytes(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ bytes: UnsafeRawPointer?,
  _ count: Int,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  guard let expiry = makeExpiry(expiry) else { return false }
  return store.store.set(
    unsafeBytes: UnsafeRawBufferPointer(start: bytes, count: bytes == nil ? 0 : count),
    forKey: String(cString: key),
    expiry: expiry
  )
}

@c @implementation
public func swiftmmkv_store_set_strings(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ values: UnsafePointer<CChar>?,
  _ size: Int,
  _ expiry: swiftmmkv_expiry
) -> Bool {
  set(makeStrings(values, size), store, key, expiry)
}

// MARK: - Reads

private func get<V: MMKVValue>(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<V>
) -> Bool {
  guard let value = store.store.value(forKey: String(cString: key), as: V.self) else {
    return false
  }
  outValue.pointee = value
  return true
}

@c @implementation
public func swiftmmkv_store_get_bool(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<Bool>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_get_int32(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<Int32>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_get_uint32(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<UInt32>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_get_int64(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<Int64>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_get_uint64(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<UInt64>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_get_float(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<Float>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_get_double(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outValue: UnsafeMutablePointer<Double>
) -> Bool {
  get(store, key, outValue)
}

@c @implementation
public func swiftmmkv_store_value_size(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ outSize: UnsafeMutablePointer<Int>
) -> Bool {
  swiftmmkv_store_get_bytes(store, key, nil, 0, outSize)
}

@c @implementation
public func swiftmmkv_store_get_string(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ buffer: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ outLength: UnsafeMutablePointer<Int>
) -> Bool {
  // The last byte of the buffer is kept for the terminator.
  let room = max(capacity, 1) - 1
  guard swiftmmkv_store_get_bytes(store, key, buffer, room, outLength) else { return false }
  if let buffer, capacity > outLength.pointee {
    buffer[outLength.pointee] = 0
  }
  return true
}

@c @implementation
public func swiftmmkv_store_get_bytes(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ buffer: UnsafeMutableRawPointer?,
  _ capacity: Int,
  _ outCount: UnsafeMutablePointer<Int>
) -> Bool {
  let buffer = UnsafeMutableRawBufferPointer(start: buffer, count: buffer == nil ? 0 : capacity)
  guard let count = store.store.copyBytes(forKey: String(cString: key), into: buffer) else {
    return false
  }
  outCount.pointee = count
  return true
}

@c @implementation
public func swiftmmkv_store_get_strings(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ buffer: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ outSize: UnsafeMutablePointer<Int>,
  _ outCount: UnsafeMutablePointer<Int>
) -> Bool {
  guard let values = store.store.value(forKey: String(cString: key), as: [String].self) else {
    return false
  }
  pack(values, into: buffer, capacity, outSize, outCount)
  return true
}

// MARK: - Keys

@c @implementation
public func swiftmmkv_store_contains(_ store: OpaquePointer, _ key: UnsafePointer<CChar>) -> Bool {
  store.store.contains(String(cString: key))
}

@c @implementation
public func swiftmmkv_store_count(_ store: OpaquePointer) -> Int {
  store.store.count
}

@c @implementation
public func swiftmmkv_store_keys(
  _ store: OpaquePointer,
  _ buffer: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ outSize: UnsafeMutablePointer<Int>,
  _ outCount: UnsafeMutablePointer<Int>
) {
  pack(store.store.keys, into: buffer, capacity, outSize, outCount)
}

/// The separator of a C call, where `nil` is the one the Swift interface defaults to.
private func makeSeparator(_ separator: UnsafePointer<CChar>?) -> String {
  separator.map { String(cString: $0) } ?? "."
}

@c @implementation
public func swiftmmkv_store_keys_under(
  _ store: OpaquePointer,
  _ prefix: UnsafePointer<CChar>,
  _ separator: UnsafePointer<CChar>?,
  _ buffer: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ outSize: UnsafeMutablePointer<Int>,
  _ outCount: UnsafeMutablePointer<Int>
) {
  let keys = store.store.keys(
    underKey: String(cString: prefix),
    separator: makeSeparator(separator)
  )
  pack(keys, into: buffer, capacity, outSize, outCount)
}

@c @implementation
public func swiftmmkv_store_remove(_ store: OpaquePointer, _ key: UnsafePointer<CChar>) -> Bool {
  store.store.removeValue(forKey: String(cString: key))
}

@c @implementation
public func swiftmmkv_store_remove_many(
  _ store: OpaquePointer,
  _ keys: UnsafePointer<CChar>?,
  _ size: Int
) {
  store.store.removeValues(forKeys: makeStrings(keys, size))
}

@c @implementation
public func swiftmmkv_store_remove_under(
  _ store: OpaquePointer,
  _ prefix: UnsafePointer<CChar>,
  _ separator: UnsafePointer<CChar>?
) {
  store.store.removeValues(
    underKey: String(cString: prefix),
    separator: makeSeparator(separator)
  )
}

@c @implementation
public func swiftmmkv_store_remove_all(_ store: OpaquePointer, _ keepingCapacity: Bool) {
  store.store.removeAll(keepingCapacity: keepingCapacity)
}

@c @implementation
public func swiftmmkv_store_import_all(_ store: OpaquePointer, _ source: OpaquePointer) -> Int {
  store.store.importAll(from: source.store)
}

@c @implementation
public func swiftmmkv_store_with_exclusive_lock(
  _ store: OpaquePointer,
  _ context: UnsafeMutableRawPointer?,
  _ body: swiftmmkv_locked_callback
) {
  store.store.withExclusiveLock { _ in body(context, store) }
}

@c @implementation
public func swiftmmkv_store_lock_exclusive(_ store: OpaquePointer) -> Bool {
  store.store.lockExclusive()
}

@c @implementation
public func swiftmmkv_store_unlock_exclusive(_ store: OpaquePointer) -> Bool {
  store.store.unlockExclusive()
}

// MARK: - Callbacks

/// The context pointer of a C callback, which is released when the last closure that calls
/// the callback is.
///
/// A listener that another thread is in the middle of calling holds on to its closure, so the
/// context outlives every call however a cancellation races with one.
private final class CallbackContext: @unchecked Sendable {
  let pointer: UnsafeMutableRawPointer?
  private let release: swiftmmkv_context_release?

  init(_ pointer: UnsafeMutableRawPointer?, release: swiftmmkv_context_release?) {
    self.pointer = pointer
    self.release = release
  }

  deinit {
    self.release?(self.pointer)
  }
}

/// The object behind a `swiftmmkv_subscription`.
private final class Subscription {
  let value: MMKVSubscription

  init(_ value: MMKVSubscription) {
    self.value = value
  }
}

@c @implementation
public func swiftmmkv_subscription_cancel(_ subscription: OpaquePointer?) {
  guard let subscription else { return }
  subscription.object(Subscription.self).value.cancel()
  subscription.release(as: Subscription.self)
}

// MARK: - Changes

/// Lends `body` a batch as C sees it, for the length of the call.
private func withCBatch(
  _ batch: MMKVStore.ChangeBatch,
  _ body: (UnsafePointer<swiftmmkv_change_batch>) -> Void
) {
  var value = swiftmmkv_change_batch()
  value.whole_store_reason = SWIFTMMKV_WHOLE_STORE_REASON_NONE
  value.is_external = batch.isExternal
  switch batch.kind {
  case .localKeys:
    value.kind = UInt32(SWIFTMMKV_CHANGE_LOCAL_KEYS)
  case .externalKeys:
    value.kind = UInt32(SWIFTMMKV_CHANGE_EXTERNAL_KEYS)
  case .wholeStore(let reason):
    value.kind = UInt32(SWIFTMMKV_CHANGE_WHOLE_STORE)
    value.whole_store_reason = reason.cValue
  }
  let keys = batch.kind.keys
  // Every key in one allocation, each ending in a NUL, and where each starts.
  var characters = [CChar]()
  var starts = [Int]()
  for key in keys {
    starts.append(characters.count)
    characters.append(contentsOf: key.utf8CString)
  }
  characters.withUnsafeBufferPointer { characters in
    let keys = starts.map { characters.baseAddress! + $0 }
    keys.withUnsafeBufferPointer { keys in
      value.keys = keys.isEmpty ? nil : keys.baseAddress
      value.key_count = keys.count
      withUnsafePointer(to: value, body)
    }
  }
}

extension MMKVStore.ChangeBatch.WholeStoreReason {
  /// The `SWIFTMMKV_WHOLE_STORE_REASON_*` constant of the reason.
  fileprivate var cValue: Int32 {
    switch self {
    case .resumed: SWIFTMMKV_WHOLE_STORE_REASON_RESUMED
    case .restoredFromBackup: SWIFTMMKV_WHOLE_STORE_REASON_RESTORED_FROM_BACKUP
    case .closed: SWIFTMMKV_WHOLE_STORE_REASON_CLOSED
    default: SWIFTMMKV_WHOLE_STORE_REASON_EXTERNAL_CHANGE
    }
  }
}

/// Whether a batch C was given is a whole-store change, or names a key that satisfies
/// `isCandidate`, as the candidate checks of ``MMKVStore/ChangeBatch`` ask. The keys are tested
/// as C holds them, until one is a candidate.
private func hasChangeCandidate(
  _ batch: UnsafePointer<swiftmmkv_change_batch>,
  where isCandidate: (UnsafePointer<CChar>) -> Bool
) -> Bool {
  let batch = batch.pointee
  guard
    batch.kind == UInt32(SWIFTMMKV_CHANGE_LOCAL_KEYS)
      || batch.kind == UInt32(SWIFTMMKV_CHANGE_EXTERNAL_KEYS)
  else {
    return true
  }
  guard let keys = batch.keys else { return false }
  return (0..<batch.key_count).contains { isCandidate(keys[$0]) }
}

/// Whether two C strings are the same.
private func isSameCString(_ a: UnsafePointer<CChar>, _ b: UnsafePointer<CChar>) -> Bool {
  var index = 0
  while a[index] == b[index] {
    if a[index] == 0 { return true }
    index += 1
  }
  return false
}

@c @implementation
public func swiftmmkv_change_batch_has_change_candidate(
  _ batch: UnsafePointer<swiftmmkv_change_batch>,
  _ key: UnsafePointer<CChar>
) -> Bool {
  hasChangeCandidate(batch, where: { isSameCString($0, key) })
}

@c @implementation
public func swiftmmkv_change_batch_has_change_candidates_under(
  _ batch: UnsafePointer<swiftmmkv_change_batch>,
  _ prefix: UnsafePointer<CChar>,
  _ separator: UnsafePointer<CChar>?
) -> Bool {
  let names = KeyNames(separator: makeSeparator(separator))
  let prefix = String(cString: prefix)
  return hasChangeCandidate(batch, where: { names.isAtOrUnder(String(cString: $0), prefix) })
}

@c @implementation
public func swiftmmkv_store_subscribe(
  _ store: OpaquePointer,
  _ context: UnsafeMutableRawPointer?,
  _ onChange: swiftmmkv_change_callback,
  _ release: swiftmmkv_context_release?
) -> OpaquePointer {
  let context = CallbackContext(context, release: release)
  let subscription = store.store.subscribe { batch in
    withCBatch(batch) { onChange(context.pointer, $0) }
  }
  return OpaquePointer(retaining: Subscription(subscription))
}

@c @implementation
public func swiftmmkv_store_subscribe_key(
  _ store: OpaquePointer,
  _ key: UnsafePointer<CChar>,
  _ context: UnsafeMutableRawPointer?,
  _ onChange: swiftmmkv_change_callback,
  _ release: swiftmmkv_context_release?
) -> OpaquePointer {
  let context = CallbackContext(context, release: release)
  let subscription = store.store.subscribe(forKey: String(cString: key)) { batch in
    withCBatch(batch) { onChange(context.pointer, $0) }
  }
  return OpaquePointer(retaining: Subscription(subscription))
}

@c @implementation
public func swiftmmkv_store_subscribe_under(
  _ store: OpaquePointer,
  _ prefix: UnsafePointer<CChar>,
  _ separator: UnsafePointer<CChar>?,
  _ context: UnsafeMutableRawPointer?,
  _ onChange: swiftmmkv_change_callback,
  _ release: swiftmmkv_context_release?
) -> OpaquePointer {
  let context = CallbackContext(context, release: release)
  let subscription = store.store.subscribe(
    underKey: String(cString: prefix),
    separator: makeSeparator(separator)
  ) { batch in
    withCBatch(batch) { onChange(context.pointer, $0) }
  }
  return OpaquePointer(retaining: Subscription(subscription))
}

@c @implementation
public func swiftmmkv_store_check_for_external_changes(_ store: OpaquePointer) {
  store.store.checkForExternalChanges()
}

// MARK: - Suspension

@c @implementation
public func swiftmmkv_store_is_suspended(_ store: OpaquePointer) -> Bool {
  store.store.isSuspended
}

@c @implementation
public func swiftmmkv_store_suspend(_ store: OpaquePointer) {
  store.store.suspend()
}

@c @implementation
public func swiftmmkv_store_resume(_ store: OpaquePointer) {
  store.store.resume()
}

// MARK: - Closing

@c @implementation
public func swiftmmkv_store_is_closed(_ store: OpaquePointer) -> Bool {
  store.store.isClosed
}

@c @implementation
public func swiftmmkv_store_close(_ store: OpaquePointer) {
  store.store.close()
}

// MARK: - Maintenance

@c @implementation
public func swiftmmkv_store_byte_size(_ store: OpaquePointer) -> Int {
  store.store.byteSize
}

@c @implementation
public func swiftmmkv_store_used_byte_size(_ store: OpaquePointer) -> Int {
  store.store.usedByteSize
}

@c @implementation
public func swiftmmkv_store_trim(_ store: OpaquePointer) {
  store.store.trim()
}

@c @implementation
public func swiftmmkv_store_release_memory(_ store: OpaquePointer) {
  store.store.releaseMemory()
}

@c @implementation
public func swiftmmkv_store_sync(_ store: OpaquePointer) {
  store.store.sync()
}

@c @implementation
public func swiftmmkv_store_is_expiry_enabled(_ store: OpaquePointer) -> Bool {
  store.store.isExpiryEnabled
}

@c @implementation
public func swiftmmkv_store_disable_expiry(_ store: OpaquePointer) -> swiftmmkv_status {
  status { () throws(MMKVError) in try store.store.disableExpiry() }
}

@c @implementation
public func swiftmmkv_store_rekey(
  _ store: OpaquePointer,
  _ encryption: swiftmmkv_encryption,
  _ key: UnsafeRawPointer?,
  _ keyCount: Int
) -> swiftmmkv_status {
  guard let encryption = makeEncryption(encryption, key, keyCount) else {
    return SWIFTMMKV_INVALID_ARGUMENT
  }
  return status { () throws(MMKVError) in try store.store.rekey(encryption) }
}

@c @implementation
public func swiftmmkv_store_back_up(
  _ store: OpaquePointer,
  _ backup: UnsafePointer<CChar>
) -> swiftmmkv_status {
  status { () throws(MMKVError) in try store.store.backUp(to: MMKVDirectory(backup)) }
}

@c @implementation
public func swiftmmkv_store_restore(
  _ store: OpaquePointer,
  _ backup: UnsafePointer<CChar>,
  _ outRestored: UnsafeMutablePointer<Bool>?
) -> swiftmmkv_status {
  status(storingInto: outRestored) { () throws(MMKVError) in
    try store.store.restore(from: MMKVDirectory(backup))
  }
}

// MARK: - Directories

@c @implementation
public func swiftmmkv_directory_contains_store(
  _ directory: UnsafePointer<CChar>,
  _ id: UnsafePointer<CChar>
) -> Bool {
  MMKVDirectory(directory).containsStore(id: MMKVStore.ID(id))
}

@c @implementation
public func swiftmmkv_directory_is_store_valid(
  _ directory: UnsafePointer<CChar>,
  _ id: UnsafePointer<CChar>
) -> Bool {
  MMKVDirectory(directory).isStoreValid(id: MMKVStore.ID(id))
}

@c @implementation
public func swiftmmkv_directory_remove_store(
  _ directory: UnsafePointer<CChar>,
  _ id: UnsafePointer<CChar>,
  _ outRemoved: UnsafeMutablePointer<Bool>?
) -> swiftmmkv_status {
  status(storingInto: outRemoved) { () throws(MMKVError) in
    try MMKVDirectory(directory).removeStore(id: MMKVStore.ID(id))
  }
}

@c @implementation
public func swiftmmkv_directory_remove_all_stores(
  _ directory: UnsafePointer<CChar>,
  _ outCount: UnsafeMutablePointer<Int>?
) -> swiftmmkv_status {
  status(storingInto: outCount) { () throws(MMKVError) in
    try MMKVDirectory(directory).removeAllStores()
  }
}

@c @implementation
public func swiftmmkv_directory_back_up_store(
  _ directory: UnsafePointer<CChar>,
  _ id: UnsafePointer<CChar>,
  _ backup: UnsafePointer<CChar>,
  _ outBackedUp: UnsafeMutablePointer<Bool>?
) -> swiftmmkv_status {
  status(storingInto: outBackedUp) { () throws(MMKVError) in
    try MMKVDirectory(directory).backUpStore(id: MMKVStore.ID(id), to: MMKVDirectory(backup))
  }
}

@c @implementation
public func swiftmmkv_directory_back_up_all_stores(
  _ directory: UnsafePointer<CChar>,
  _ backup: UnsafePointer<CChar>,
  _ outCount: UnsafeMutablePointer<Int>?
) -> swiftmmkv_status {
  status(storingInto: outCount) { () throws(MMKVError) in
    try MMKVDirectory(directory).backUpAllStores(to: MMKVDirectory(backup))
  }
}

@c @implementation
public func swiftmmkv_directory_restore_store(
  _ directory: UnsafePointer<CChar>,
  _ id: UnsafePointer<CChar>,
  _ backup: UnsafePointer<CChar>,
  _ outRestored: UnsafeMutablePointer<Bool>?
) -> swiftmmkv_status {
  status(storingInto: outRestored) { () throws(MMKVError) in
    try MMKVDirectory(directory).restoreStore(id: MMKVStore.ID(id), from: MMKVDirectory(backup))
  }
}

@c @implementation
public func swiftmmkv_directory_restore_all_stores(
  _ directory: UnsafePointer<CChar>,
  _ backup: UnsafePointer<CChar>,
  _ outCount: UnsafeMutablePointer<Int>?
) -> swiftmmkv_status {
  status(storingInto: outCount) { () throws(MMKVError) in
    try MMKVDirectory(directory).restoreAllStores(from: MMKVDirectory(backup))
  }
}

// MARK: - Logging

@c @implementation
public func swiftmmkv_log_minimum_level() -> swiftmmkv_log_level {
  MMKVLog.minimumLevel.map { swiftmmkv_log_level($0.rawValue) } ?? SWIFTMMKV_LOG_NONE
}

@c @implementation
public func swiftmmkv_log_set_minimum_level(_ level: swiftmmkv_log_level) {
  if level == SWIFTMMKV_LOG_NONE {
    MMKVLog.minimumLevel = nil
  } else if let level = MMKVLog.Level(rawValue: Int(level)) {
    MMKVLog.minimumLevel = level
  }
}

@c @implementation
public func swiftmmkv_log_set_handler(
  _ context: UnsafeMutableRawPointer?,
  _ handler: swiftmmkv_log_callback?,
  _ release: swiftmmkv_context_release?
) {
  // Without a handler nothing holds on to the context, which releases it straight away.
  let context = CallbackContext(context, release: release)
  guard let handler else { return MMKVLog.setHandler(nil) }
  MMKVLog.setHandler { message in
    message.text.withCString { text in
      message.file.withCString { file in
        message.function.withCString { function in
          handler(
            context.pointer,
            swiftmmkv_log_level(message.level.rawValue),
            text,
            file,
            function,
            Int32(clamping: message.line)
          )
        }
      }
    }
  }
}

// MARK: - Integrity Failures

@c @implementation
public func swiftmmkv_subscribe_to_integrity_failures(
  _ context: UnsafeMutableRawPointer?,
  _ onFailure: swiftmmkv_integrity_failure_callback,
  _ release: swiftmmkv_context_release?
) -> OpaquePointer {
  let context = CallbackContext(context, release: release)
  let subscription = MMKVStore.subscribeToIntegrityFailures { failure in
    let kind =
      switch failure.kind {
      case .checksum: SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM
      case .fileLength: SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH
      case .wrongEncryptionKey: SWIFTMMKV_INTEGRITY_FAILURE_WRONG_ENCRYPTION_KEY
      }
    failure.id.rawValue.withCString { onFailure(context.pointer, $0, kind) }
  }
  return OpaquePointer(retaining: Subscription(subscription))
}
