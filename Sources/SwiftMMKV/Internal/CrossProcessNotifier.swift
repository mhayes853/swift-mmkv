import _SwiftMMKVCore

#if canImport(Darwin)
  import Darwin
  import Dispatch
  import notify
#endif

/// Cross-process push notifications for one multi-process store.
///
/// On Apple platforms this uses Darwin notifications (`notify_post` / `notify_register_dispatch`),
/// which reach other processes in the same sandbox (such as an app and its extensions) with no
/// polling and no extra entitlements. Rapid bursts of writes are coalesced while isolated writes
/// post synchronously so short-lived processes (such as app extensions) do not exit before their
/// notification goes out.
///
/// On other platforms this is a no-op and automatic detection relies on ``ExternalChangePoller``.
final class CrossProcessNotifier: Sendable {
  static func notificationName(forFileKey fileKey: String) -> String {
    "swiftmmkv.change.\(fileKey)"
  }

  static func notificationName(for configuration: MMKVConfiguration) -> String {
    let root = StorePaths.normalizedRoot(configuration.directory.path)
    let dataPath = StorePaths.dataPath(id: configuration.id.rawValue, root: root)
    let fileKey = StorePaths.md5Hex(StorePaths.metaPath(dataPath: dataPath))
    return Self.notificationName(forFileKey: fileKey)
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

    init(name: String) {
      self.name = name
    }

    func post() {
      let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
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
          state.lastPostNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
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
  #else
    init(name: String) {}
    func post() {}
    func flush(closing: Bool = false) {}
    func subscribe(_ onNotification: @escaping @Sendable () -> Void) -> MMKVSubscription? { nil }
  #endif
}
