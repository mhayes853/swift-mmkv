/// How to open a store, as MMKV's `MMKVConfig` describes it, and how the open store watches for
/// other processes' changes.
struct StoreConfiguration: Sendable {
  var id: String
  var rootDirectory: String
  var isMultiProcess: Bool
  var isReadOnly: Bool
  /// The size in bytes to create the data file with, rounded up to whole pages.
  var expectedCapacity: Int
  /// Whether to keep what can be read from a file that fails its integrity check, rather than
  /// discarding it.
  var recoverOnError: Bool
  var compareBeforeSet: Bool
  /// The largest key-value pair the store accepts, or 0 for no limit.
  var itemSizeLimit: UInt32
  /// The key the store is encrypted with, or `nil` for a plain-text store.
  var encryptionKey: [UInt8]?
  /// Whether `encryptionKey` is an AES-256 key rather than an AES-128 one.
  var isAES256: Bool
  /// How a multi-process store watches for other processes' changes.
  var externalChanges: MMKVConfiguration.ExternalChanges
  var fileSystem: FileSystem

  init(
    id: String,
    rootDirectory: String,
    isMultiProcess: Bool,
    isReadOnly: Bool = false,
    expectedCapacity: Int = 0,
    recoverOnError: Bool = false,
    compareBeforeSet: Bool = false,
    itemSizeLimit: UInt32 = 0,
    encryptionKey: [UInt8]? = nil,
    isAES256: Bool = false,
    externalChanges: MMKVConfiguration.ExternalChanges = .manual,
    fileSystem: FileSystem = .live
  ) {
    self.id = id
    self.rootDirectory = rootDirectory
    self.isMultiProcess = isMultiProcess
    self.isReadOnly = isReadOnly
    self.expectedCapacity = expectedCapacity
    self.recoverOnError = recoverOnError
    self.compareBeforeSet = compareBeforeSet
    self.itemSizeLimit = itemSizeLimit
    self.encryptionKey = encryptionKey
    self.isAES256 = isAES256
    self.externalChanges = externalChanges
    self.fileSystem = fileSystem
  }
}
