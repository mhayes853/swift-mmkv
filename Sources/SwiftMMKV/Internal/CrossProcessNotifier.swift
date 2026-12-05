#if canImport(Darwin)
  import Darwin
  import Dispatch
  import notify
#endif

/// Cross-process push notifications for a multi-process store.
///
/// On Apple platforms this uses Darwin notifications (`notify_post` / `notify_register_dispatch`),
/// which reach other processes in the same sandbox (such as an app and its extensions) with no
/// polling and no extra entitlements. On other platforms this is a no-op and automatic detection
/// relies on ``ExternalChangePoller``.
enum CrossProcessNotifier {
  /// A registration listening for notifications on one store's name.
  final class Subscription: @unchecked Sendable {
    #if canImport(Darwin)
      private let token: Lock<Int32?>

      fileprivate init(token: Int32) {
        self.token = Lock(token)
      }

      deinit {
        self.cancel()
      }

      func cancel() {
        let token = self.token.withLock { token -> Int32? in
          defer { token = nil }
          return token
        }
        if let token {
          _ = notify_cancel(token)
        }
      }
    #else
      func cancel() {}
    #endif
  }

  /// Posts notifications for one store's name, coalescing rapid bursts of writes while delivering
  /// isolated writes synchronously so short-lived processes (such as app extensions) do not exit
  /// before their notification goes out.
  final class Publisher: Sendable {
    #if canImport(Darwin)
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
          CrossProcessNotifier.queue.asyncAfter(
            deadline: .now() + .nanoseconds(Int(delayNanos))
          ) { [weak self] in
            self?.flush()
          }
        case .none:
          break
        }
      }

      func flush() {
        let shouldPost = self.state.withLock { state in
          guard state.trailingScheduled else { return false }
          state.trailingScheduled = false
          state.lastPostNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
          return true
        }
        if shouldPost {
          _ = notify_post(self.name)
        }
      }

      func close() {
        let shouldPost = self.state.withLock { state in
          state.isClosed = true
          guard state.trailingScheduled else { return false }
          state.trailingScheduled = false
          return true
        }
        if shouldPost {
          _ = notify_post(self.name)
        }
      }
    #else
      init(name: String) {}
      func post() {}
      func flush() {}
      func close() {}
    #endif
  }

  #if canImport(Darwin)
    fileprivate static let queue = DispatchQueue(
      label: "swiftmmkv.external-changes.notifications",
      qos: .utility
    )

    static func subscribe(
      name: String,
      _ onNotification: @escaping @Sendable () -> Void
    ) -> Subscription? {
      var token: Int32 = NOTIFY_TOKEN_INVALID
      let status = notify_register_dispatch(name, &token, Self.queue) { _ in
        onNotification()
      }
      guard status == NOTIFY_STATUS_OK, token != NOTIFY_TOKEN_INVALID else { return nil }
      return Subscription(token: token)
    }
  #else
    static func subscribe(
      name: String,
      _ onNotification: @escaping @Sendable () -> Void
    ) -> Subscription? {
      nil
    }
  #endif
}
