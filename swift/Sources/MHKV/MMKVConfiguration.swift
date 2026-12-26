/// Describes which MMKV store to open and how to open it.
///
/// A store is a pair of files named after ``id`` inside ``directory``. Opening the same pair
/// twice in one process shares the underlying store. Both opens must agree on ``isReadOnly``.
/// The first open selects the other instance-wide settings.
///
/// ```swift
/// let configuration = MMKVConfiguration(
///   directory: MMKVDirectory(path: "/path/to/app/files/mmkv"),
///   mode: .singleProcess
/// )
/// let store = try MMKVStore(configuration)
/// ```
public struct MMKVConfiguration: Sendable, Hashable {
  /// The store's identifier, which names its files inside ``directory``.
  public var id: MMKVStore.ID

  /// The directory holding the store's files. It is created if it does not exist, unless the
  /// store is read-only.
  public var directory: MMKVDirectory

  /// Whether anything else may have the store's files open.
  public var mode: Mode

  /// Whether writes and removals are rejected. To change this setting, close the store first.
  public var isReadOnly: Bool

  /// The key the store's contents are encrypted with, or `nil` for a plain-text store.
  public var encryption: Encryption?

  /// The size in bytes to create the store's file with. Zero uses one memory page.
  public var expectedCapacity: Int

  /// How much extra room the store can reserve under sustained write pressure.
  public var growth: Growth

  /// When to reclaim space left by overwritten or removed records.
  ///
  /// Only writable single-process stores perform opportunistic compaction.
  public var compaction: Compaction

  /// What to do when the store's file fails its integrity check.
  public var recovery: Recovery

  /// Whether a write is skipped when the key already holds an identical value, which keeps the
  /// file from growing. MMKV ignores this for encrypted stores and stores with expiring keys.
  public var compareBeforeSet: Bool

  /// The largest key-value pair the store accepts, in bytes, or `nil` for no limit.
  public var itemSizeLimit: Int?

  /// The data protection the store's files are given each time the store is opened, on Apple's
  /// platforms. A read-only store's files are left as they are.
  public var fileProtection: FileProtection

  /// How long the store keeps a value written without an expiry of its own.
  ///
  /// This belongs to the ``MMKVStore`` opened with this configuration and not to the store's
  /// files, so it applies to that store's writes alone. Values that are already stored keep
  /// whatever expiry they were written with.
  ///
  /// The first write that expires switches the store's file to a format that react-native-mmkv
  /// has no option for, so leave this as ``MMKVExpiry/never`` for a store shared with
  /// JavaScript.
  public var defaultExpiry: MMKVExpiry

  /// How a multi-process store watches for changes made by another process or another copy of
  /// MMKV.
  ///
  /// Single-process stores ignore this option.
  public var externalChanges: ExternalChanges

  /// Creates a configuration.
  ///
  /// - Parameters:
  ///   - id: The store's identifier.
  ///   - directory: The directory holding the store's files.
  ///   - mode: Whether anything else may have the store's files open. There is no default
  ///     because the wrong choice corrupts data: see ``Mode``.
  ///   - isReadOnly: Whether writes are rejected.
  ///   - encryption: The key the store's contents are encrypted with.
  ///   - expectedCapacity: The size in bytes to create the store's file with.
  ///   - growth: Whether frequent compactions can trigger extra file growth.
  ///   - compaction: Whether to also compact the store while it is idle.
  ///   - recovery: What to do when the store's file fails its integrity check.
  ///   - compareBeforeSet: Whether a write of an identical value is skipped.
  ///   - itemSizeLimit: The largest key-value pair the store accepts, in bytes.
  ///   - fileProtection: The data protection the store's files are given on Apple's platforms.
  ///   - defaultExpiry: How long the store keeps a value written without an expiry of its own.
  ///   - externalChanges: How a multi-process store watches for external changes.
  public init(
    id: MMKVStore.ID = .default,
    directory: MMKVDirectory,
    mode: Mode,
    isReadOnly: Bool = false,
    encryption: Encryption? = nil,
    expectedCapacity: Int = 0,
    growth: Growth = .default,
    compaction: Compaction = .onDemand,
    recovery: Recovery = .discard,
    compareBeforeSet: Bool = false,
    itemSizeLimit: Int? = nil,
    fileProtection: FileProtection = .completeUntilFirstUserAuthentication,
    defaultExpiry: MMKVExpiry = .never,
    externalChanges: ExternalChanges = .default
  ) {
    self.id = id
    self.directory = directory
    self.mode = mode
    self.isReadOnly = isReadOnly
    self.encryption = encryption
    self.expectedCapacity = expectedCapacity
    self.growth = growth
    self.compaction = compaction
    self.recovery = recovery
    self.compareBeforeSet = compareBeforeSet
    self.itemSizeLimit = itemSizeLimit
    self.fileProtection = fileProtection
    self.defaultExpiry = defaultExpiry
    self.externalChanges = externalChanges
  }
}

extension MMKVConfiguration {
  /// A configuration for a single-process store in a new temporary directory, for stores that
  /// do not need to last, such as those of tests and previews.
  ///
  /// ```swift
  /// let store = try MMKVStore(.temporary())
  /// ```
  ///
  /// Every call uses a different directory, so the store starts empty. It is a store like any
  /// other, in ``MMKVDirectory/temporary()``, and lasts until the system clears its temporary
  /// directory.
  ///
  /// - Parameter id: The store's identifier.
  public static func temporary(id: MMKVStore.ID = .default) -> MMKVConfiguration {
    MMKVConfiguration(id: id, directory: .temporary(), mode: .singleProcess)
  }
}

extension MMKVConfiguration {
  /// Whether anything other than this copy of MMKV may have a store's files open.
  ///
  /// Every opener of a file must agree on the mode. An opener in single-process mode never locks
  /// the file or looks for changes, so mixing modes loses writes just as two single-process
  /// openers would.
  public enum Mode: Sendable, Hashable {
    /// Nothing else has the store's files open, so reads and writes take no file lock.
    case singleProcess

    /// Another process, or another copy of MMKV in this process, may have the store's files
    /// open. Every operation takes a file lock and picks up the other side's changes.
    ///
    /// An app that links react-native-mmkv has a second copy of MMKV in its process, so a store
    /// shared with JavaScript needs this mode here and `mode: 'multi-process'` there.
    ///
    /// This is unavailable on WebAssembly, because WASI has no file locks.
    #if os(WASI)
      @available(
        *,
        unavailable,
        message:
          "WASI has no file locks, so a store cannot be shared between processes. Use '.singleProcess'."
      )
    #endif
    case multiProcess

    var isMultiProcess: Bool {
      #if os(WASI)
        false
      #else
        self == .multiProcess
      #endif
    }
  }

  /// How the store grows when a write runs out of room. The first open selects the policy.
  public struct Growth: Sendable, Hashable {
    let adaptiveLimit: Int

    /// Grow to fit the live records, the incoming write and room for future appends.
    public static let `default` = Self(adaptiveLimit: 0)

    /// Reserve extra room when repeated overwrites cause frequent compactions.
    ///
    /// This can reduce write stalls at the cost of more disk space, resident memory and
    /// work on reopen. Only writable single-process stores without encryption or key
    /// expiration use adaptive growth. Calling ``MMKVStore/trim()`` can reclaim the space.
    ///
    /// - Parameter capacity: The file size in bytes up to which the store may grow
    ///   proactively, rounded down to whole pages. Nonpositive values disable extra
    ///   growth. The initial capacity and ordinary growth can still exceed this size.
    public static func adaptive(upTo capacity: Int) -> Self {
      // Record offsets are 32-bit. Round down so the mapping stays within the budget.
      let limit = min(max(0, capacity), maximumDataSize)
      return Self(adaptiveLimit: limit - limit % pageSize)
    }
  }

  /// When the store reclaims space for appends. Every policy still compacts synchronously
  /// when a write runs out of room. The first open of the store selects its policy.
  public struct Compaction: Sendable, Hashable {
    let idleInterval: Duration?

    private init(idleInterval: Duration?) {
      self.idleInterval = idleInterval
    }

    /// Compact as needed by store operations, without scheduling background work.
    public static let onDemand = Self(idleInterval: nil)

    /// Also try to compact a nearly full store after at least 500 ms of inactivity.
    public static let opportunistic = Self.opportunistic(after: .milliseconds(500))

    /// Try to reclaim space between bursts of activity, without shrinking the file.
    ///
    /// Reads and writes arriving during a rewrite wait for it to finish. This can move
    /// stalls out of a burst at the cost of more disk writes. Read-only and multi-process
    /// stores ignore this option. Intervals shorter than 1 ms are clamped to 1 ms.
    ///
    /// The checks run on a background thread. Where there are no threads, as in most WebAssembly
    /// hosts, the store compacts on demand alone.
    public static func opportunistic(after idleInterval: Duration) -> Self {
      Self(idleInterval: max(idleInterval, .milliseconds(1)))
    }
  }

  /// The cipher and key a store's contents are encrypted with.
  public enum Encryption: Sendable, Hashable {
    /// AES-128 in CFB mode, with a key of 1 to 16 bytes.
    case aes128(key: [UInt8])

    /// AES-256 in CFB mode, with a key of 1 to 32 bytes.
    case aes256(key: [UInt8])

    /// AES-128 with the UTF-8 bytes of `key`, which is how react-native-mmkv passes its
    /// `encryptionKey`.
    public static func aes128(key: String) -> Self {
      .aes128(key: Array(key.utf8))
    }

    /// AES-256 with the UTF-8 bytes of `key`, which is how react-native-mmkv passes its
    /// `encryptionKey`.
    public static func aes256(key: String) -> Self {
      .aes256(key: Array(key.utf8))
    }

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

  /// What to do when a store's file fails its integrity check, which can happen after the
  /// process is killed in the middle of a write.
  public enum Recovery: Sendable, Hashable {
    /// Discard the file's contents and start empty.
    case discard

    /// Keep whatever key-value pairs can still be read.
    case recover
  }

  /// The data protection a store's files are given, which decides when iOS lets them be read.
  ///
  /// A store's file is mapped into memory, and iOS ends a process that touches a mapped file
  /// the device's lock has made unreadable. The classes that make a file unreadable while the
  /// device is locked are therefore not offered, and a store whose files have one, as every
  /// file of an app with the data protection entitlement set to `complete` does, is moved out
  /// of it by default.
  ///
  /// Nothing happens on a platform without data protection.
  public enum FileProtection: Sendable, Hashable {
    /// The files can be read once the device has been unlocked for the first time since it
    /// started, which is what iOS gives an app's files by default and what MMKV gives a
    /// store's files itself, react-native-mmkv's copy included.
    case completeUntilFirstUserAuthentication

    /// The files can always be read, even before the device is first unlocked.
    case none

    /// The files keep whatever protection they have.
    case unchanged
  }

  /// How a multi-process store watches for changes made by another process or another copy of
  /// MMKV.
  ///
  /// Watching runs only while the store has at least one active listener, pauses while the
  /// store is suspended, and stops when the store is closed. Writing to a multi-process store
  /// posts cross-process notifications whenever notifications are enabled, even without local
  /// listeners, so other processes using this package hear about the writes immediately.
  ///
  /// Cross-process push notifications use Darwin notifications on Apple platforms and `inotify`
  /// on Linux and Android. On other platforms, automatic detection relies on polling.
  public struct ExternalChanges: Sendable, Hashable {
    package static let defaultPollInterval: Duration = .milliseconds(250)
    package static let minimumPollInterval: Duration = .milliseconds(1)

    package let usesNotifications: Bool
    package let pollInterval: Duration?

    private init(usesNotifications: Bool, pollInterval: Duration?) {
      self.usesNotifications = usesNotifications
      self.pollInterval = pollInterval
    }

    /// Cross-process notifications between `mhkv` instances plus polling every 250 ms
    /// for other writers such as `react-native-mmkv`.
    public static let `default` = Self(
      usesNotifications: true,
      pollInterval: Self.defaultPollInterval
    )

    /// Cross-process notifications between `mhkv` instances, with no polling timer.
    public static let notificationsOnly = Self(usesNotifications: true, pollInterval: nil)

    /// Polls the store's mapped metadata every `interval`, optionally also posting and
    /// listening for cross-process notifications.
    ///
    /// Intervals shorter than 1 millisecond are clamped to 1 millisecond.
    public static func polling(
      every interval: Duration,
      notifications: Bool = true
    ) -> Self {
      Self(
        usesNotifications: notifications,
        pollInterval: max(interval, Self.minimumPollInterval)
      )
    }

    /// Checks only on reads, writes, and ``MMKVStore/checkForExternalChanges()``.
    public static let manual = Self(usesNotifications: false, pollInterval: nil)
  }
}
