import _SwiftMMKVCore

#if canImport(Darwin)
  import Darwin
  import Dispatch
  import notify
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Cross-process push notifications for one multi-process store.
///
/// On Apple platforms this uses Darwin notifications (`notify_post` / `notify_register_dispatch`),
/// which reach other processes in the same sandbox (such as an app and its extensions) with no
/// polling and no extra entitlements. Rapid bursts of writes are coalesced while isolated writes
/// post synchronously so short-lived processes (such as app extensions) do not exit before their
/// notification goes out.
///
/// On Linux and Android this uses `inotify` on the store's `.crc` metadata file paired with
/// `utimensat` on write, waking watchers in other processes without altering file contents or
/// creating extra files.
///
/// On other platforms this is a no-op and automatic detection relies on ``ExternalChangePoller``.
final class CrossProcessNotifier: Sendable {
  static func metaFilePath(for configuration: MMKVConfiguration) -> String {
    let root = StorePaths.normalizedRoot(configuration.directory.path)
    let dataPath = StorePaths.dataPath(id: configuration.id.rawValue, root: root)
    return StorePaths.metaPath(dataPath: dataPath)
  }

  static func notificationName(for configuration: MMKVConfiguration) -> String {
    Self.notificationName(forMetaFilePath: Self.metaFilePath(for: configuration))
  }

  private static func notificationName(forMetaFilePath metaFilePath: String) -> String {
    "swiftmmkv.change.\(StorePaths.md5Hex(metaFilePath))"
  }

  #if canImport(Darwin)
    private static let queue = DispatchQueue(
      label: "swiftmmkv.external-changes.notifications",
      qos: .utility
    )
    private static let coalesceWindowNanos: UInt64 = 1_000_000  // 1 ms

    private struct State {
      var lastPostNanos: UInt64 = 0
      var trailingScheduled = false
      var isClosed = false
    }

    private let name: String
    private let state = Lock(State())

    init(metaFilePath: String) {
      self.name = Self.notificationName(forMetaFilePath: metaFilePath)
    }

    func post() {
      let now = MonotonicInstant.now().nanoseconds
      enum Action {
        case postNow
        case scheduleTrailing(UInt64)
        case none
      }
      let action: Action = self.state.withLock { state in
        guard !state.isClosed else { return .none }
        let elapsed =
          now >= state.lastPostNanos ? now - state.lastPostNanos : Self.coalesceWindowNanos
        if state.lastPostNanos == 0 || elapsed >= Self.coalesceWindowNanos {
          state.lastPostNanos = now
          state.trailingScheduled = false
          return .postNow
        }
        guard !state.trailingScheduled else { return .none }
        state.trailingScheduled = true
        return .scheduleTrailing(Self.coalesceWindowNanos - elapsed)
      }
      switch action {
      case .postNow:
        _ = notify_post(self.name)
      case .scheduleTrailing(let delayNanos):
        Self.queue.asyncAfter(deadline: .now() + .nanoseconds(Int(delayNanos))) { [weak self] in
          self?.flush()
        }
      case .none:
        break
      }
    }

    func flush(closing: Bool = false) {
      let shouldPost = self.state.withLock { state in
        if closing { state.isClosed = true }
        guard state.trailingScheduled else { return false }
        state.trailingScheduled = false
        if !closing {
          state.lastPostNanos = MonotonicInstant.now().nanoseconds
        }
        return true
      }
      if shouldPost {
        _ = notify_post(self.name)
      }
    }

    func subscribe(_ onNotification: @escaping @Sendable () -> Void) -> MMKVSubscription? {
      var token: Int32 = NOTIFY_TOKEN_INVALID
      let status = notify_register_dispatch(self.name, &token, Self.queue) { _ in
        onNotification()
      }
      guard status == NOTIFY_STATUS_OK, token != NOTIFY_TOKEN_INVALID else { return nil }
      return MMKVSubscription { [token] in _ = notify_cancel(token) }
    }
  #elseif os(Linux) || os(Android)
    private static let coalesceWindowNanos: UInt64 = 1_000_000  // 1 ms

    private struct State: Sendable {
      var lastPostNanos: UInt64 = 0
      var trailingScheduled = false
      var isClosed = false
    }

    private let metaFilePath: String
    /// Pre-encoded NUL-terminated UTF-8 path so `utimensat` never bridges or allocates a C string.
    private let metaFilePathCString: [CChar]
    private let state = Lock(State())

    init(metaFilePath: String) {
      self.metaFilePath = metaFilePath
      self.metaFilePathCString = Array(metaFilePath.utf8CString)
    }

    private func touchMetaFile() {
      // Updating the `.crc` file's timestamps emits `IN_ATTRIB` to every inotify watcher on its
      // inode without altering file contents or taking any lock.
      self.metaFilePathCString.withUnsafeBufferPointer { path in
        guard let base = path.baseAddress else { return }
        _ = utimensat(Int32(AT_FDCWD), base, nil, 0)
      }
    }

    func post() {
      let now = MonotonicInstant.now().nanoseconds
      enum Action {
        case postNow
        case scheduleTrailing(MonotonicInstant)
        case none
      }
      let action: Action = self.state.withLock { state in
        guard !state.isClosed else { return .none }
        let elapsed =
          now >= state.lastPostNanos ? now - state.lastPostNanos : Self.coalesceWindowNanos
        if state.lastPostNanos == 0 || elapsed >= Self.coalesceWindowNanos {
          state.lastPostNanos = now
          state.trailingScheduled = false
          return .postNow
        }
        guard !state.trailingScheduled else { return .none }
        state.trailingScheduled = true
        return .scheduleTrailing(
          MonotonicInstant(nanoseconds: state.lastPostNanos &+ Self.coalesceWindowNanos)
        )
      }
      switch action {
      case .postNow:
        self.touchMetaFile()
      case .scheduleTrailing(let deadline):
        NotificationFlusher.shared.schedule(at: deadline) { [weak self] in
          self?.flush()
        }
      case .none:
        break
      }
    }

    func flush(closing: Bool = false) {
      let shouldPost = self.state.withLock { state in
        if closing { state.isClosed = true }
        guard state.trailingScheduled else { return false }
        state.trailingScheduled = false
        if !closing {
          state.lastPostNanos = MonotonicInstant.now().nanoseconds
        }
        return true
      }
      if shouldPost {
        self.touchMetaFile()
      }
    }

    func subscribe(_ onNotification: @escaping @Sendable () -> Void) -> MMKVSubscription? {
      InotifyWatcher.shared.add(path: self.metaFilePath, onEvent: onNotification)
    }
  #else
    init(metaFilePath: String) {}
    func post() {}
    func flush(closing: Bool = false) {}
    func subscribe(_ onNotification: @escaping @Sendable () -> Void) -> MMKVSubscription? { nil }
  #endif
}

#if os(Linux) || os(Android)
  /// One shared background thread that runs coalesced trailing `utimensat` flushes for
  /// ``CrossProcessNotifier`` on Linux and Android, sleeping with zero CPU while idle.
  private final class NotificationFlusher: Sendable {
    static let shared = NotificationFlusher()

    private struct Pending: Sendable {
      let deadline: MonotonicInstant
      let action: @Sendable () -> Void
    }

    private struct State: Sendable {
      var pending = [Pending]()
      var hasStartedThread = false
    }

    private let state = ConditionLock(State())

    private init() {}

    func schedule(at deadline: MonotonicInstant, _ action: @escaping @Sendable () -> Void) {
      self.state.withLock { state, condition in
        state.pending.append(Pending(deadline: deadline, action: action))
        if !state.hasStartedThread {
          state.hasStartedThread = startDetachedThread { self.runLoop() }
        }
        condition.signal()
      }
    }

    private func runLoop() {
      while true {
        let due: [@Sendable () -> Void] = self.state.withLock { state, condition in
          while state.pending.isEmpty {
            condition.wait()
          }
          let now = MonotonicInstant.now()
          var due = [@Sendable () -> Void]()
          var remaining = [Pending]()
          var earliest = MonotonicInstant.distantFuture
          for item in state.pending {
            if item.deadline <= now {
              due.append(item.action)
            } else {
              remaining.append(item)
              if item.deadline < earliest {
                earliest = item.deadline
              }
            }
          }
          state.pending = remaining
          if due.isEmpty {
            condition.wait(until: earliest, now: now)
          }
          return due
        }
        for action in due { action() }
      }
    }
  }

  /// One shared lazy `inotify` reader thread for every subscribed multi-process store on Linux
  /// and Android.
  ///
  /// The thread is created when the first store subscribes and blocks in `read(2)` with zero CPU
  /// usage while idle. Handlers are reference-counted per watch descriptor because `inotify`
  /// returns the same watch descriptor when two paths in one process share an inode (such as
  /// hard-linked stores).
  private final class InotifyWatcher: Sendable {
    static let shared = InotifyWatcher()

    private static let watchMask: UInt32 = UInt32(IN_ATTRIB) | UInt32(IN_MODIFY)

    private struct State: Sendable {
      var inotifyFD: Int32 = -1
      var nextID: UInt64 = 1
      var handlersByWD = [Int32: [UInt64: @Sendable () -> Void]]()
      var hasStartedThread = false
    }

    private let state = Lock(State())

    private init() {}

    func add(
      path: String,
      onEvent: @escaping @Sendable () -> Void
    ) -> MMKVSubscription? {
      let registered: (wd: Int32, id: UInt64)? = self.state.withLock { state in
        if state.inotifyFD < 0 {
          let fd = inotify_init1(Int32(IN_CLOEXEC))
          guard fd >= 0 else { return nil }
          state.inotifyFD = fd
        }
        let wd = inotify_add_watch(state.inotifyFD, path, Self.watchMask)
        guard wd >= 0 else { return nil }
        let id = state.nextID
        state.nextID = state.nextID == .max ? 1 : state.nextID + 1
        state.handlersByWD[wd, default: [:]][id] = onEvent
        if !state.hasStartedThread {
          guard startDetachedThread({ self.runLoop() }) else {
            self.removeLocked(wd: wd, id: id, from: &state)
            return nil
          }
          state.hasStartedThread = true
        }
        return (wd, id)
      }
      guard let registered else { return nil }
      return MMKVSubscription { self.remove(wd: registered.wd, id: registered.id) }
    }

    private func remove(wd: Int32, id: UInt64) {
      self.state.withLock { self.removeLocked(wd: wd, id: id, from: &$0) }
    }

    private func removeLocked(wd: Int32, id: UInt64, from state: inout State) {
      guard var handlers = state.handlersByWD[wd] else { return }
      handlers.removeValue(forKey: id)
      if handlers.isEmpty {
        state.handlersByWD.removeValue(forKey: wd)
        if state.inotifyFD >= 0 {
          // Bionic declares `inotify_rm_watch`'s watch descriptor as `uint32_t`, while glibc
          // declares it as `int`; `wd` is always non-negative.
          _ = inotify_rm_watch(state.inotifyFD, numericCast(wd))
        }
      } else {
        state.handlersByWD[wd] = handlers
      }
    }

    private func runLoop() {
      let fd = self.state.withLock { $0.inotifyFD }
      guard fd >= 0 else { return }
      let headerSize = MemoryLayout<inotify_event>.size
      withUnsafeTemporaryAllocation(
        byteCount: 4096,
        alignment: MemoryLayout<inotify_event>.alignment
      ) { buffer in
        while true {
          let bytesRead = read(fd, buffer.baseAddress, buffer.count)
          if bytesRead < 0 {
            if errno == EINTR { continue }
            break
          }
          if bytesRead == 0 { break }

          var firstWD: Int32 = -1
          var extraWDs: Set<Int32>?
          var overflowed = false
          var offset = 0
          while offset + headerSize <= bytesRead {
            let event = buffer.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
            let step = headerSize + Int(event.len)
            guard step >= headerSize, offset <= bytesRead - step else { break }
            offset += step

            if event.mask & UInt32(IN_Q_OVERFLOW) != 0 {
              overflowed = true
            } else if event.mask & Self.watchMask != 0 {
              if firstWD == -1 {
                firstWD = event.wd
              } else if event.wd != firstWD {
                if extraWDs == nil {
                  extraWDs = [event.wd]
                } else {
                  extraWDs!.insert(event.wd)
                }
              }
            }
          }

          guard overflowed || firstWD != -1 else { continue }
          let handlers: [@Sendable () -> Void] = self.state.withLock { state in
            if overflowed {
              return state.handlersByWD.values.flatMap(\.values)
            }
            guard let extraWDs else {
              return state.handlersByWD[firstWD].map { Array($0.values) } ?? []
            }
            var result = state.handlersByWD[firstWD].map { Array($0.values) } ?? []
            for wd in extraWDs {
              if let map = state.handlersByWD[wd] {
                result.append(contentsOf: map.values)
              }
            }
            return result
          }
          for handler in handlers { handler() }
        }
      }
    }
  }
#endif
