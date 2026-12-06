#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// One shared background thread that polls every subscribed multi-process store whose
/// configuration enables polling.
///
/// The thread is created lazily when the first store registers, sleeps with zero CPU usage when
/// no store is registered, and uses a monotonic clock so wall-clock jumps never stall or flood it.
final class ExternalChangePoller: Sendable {
  static let shared = ExternalChangePoller()

  private struct Entry: Sendable {
    let intervalNanos: UInt64
    var nextDeadline: MonotonicInstant
    let check: @Sendable () -> Void
  }

  private struct State: Sendable {
    var nextID: UInt64 = 1
    var entries = [UInt64: Entry]()
    var hasStartedThread = false
  }

  private let state = ConditionLock(State())

  private init() {}

  /// Registers `check` to run every `interval` until the returned subscription is cancelled.
  ///
  /// Cancelling does not wait for an in-flight `check` on the poller thread, so it is safe to
  /// cancel from inside `check` itself (for example, closing a store from a listener). Callers
  /// rely on ``StoreGate`` to drain in-flight checks on suspend or close.
  func add(interval: Duration, check: @escaping @Sendable () -> Void) -> MMKVSubscription {
    let intervalNanos = interval.clampedNanoseconds(
      minimum: MMKVConfiguration.ExternalChanges.minimumPollInterval
    )
    let now = MonotonicInstant.now()
    let id = self.state.withLock { state, condition -> UInt64 in
      let id = state.nextID
      state.nextID = state.nextID == .max ? 1 : state.nextID + 1
      state.entries[id] = Entry(
        intervalNanos: intervalNanos,
        nextDeadline: now.advanced(byNanoseconds: intervalNanos),
        check: check
      )
      if !state.hasStartedThread {
        state.hasStartedThread = true
        self.startThread()
      }
      condition.signal()
      return id
    }
    return MMKVSubscription { self.remove(id) }
  }

  private func remove(_ id: UInt64) {
    self.state.withLock { state, condition in
      if state.entries.removeValue(forKey: id) != nil {
        condition.signal()
      }
    }
  }

  private func startThread() {
    var attr = pthread_attr_t()
    pthread_attr_init(&attr)
    pthread_attr_setdetachstate(&attr, Int32(PTHREAD_CREATE_DETACHED))
    defer { pthread_attr_destroy(&attr) }
    let context = Unmanaged.passUnretained(self).toOpaque()
    #if canImport(Darwin)
      var thread: pthread_t?
      _ = pthread_create(&thread, &attr, { runPollerThread($0) }, context)
    #else
      var thread = pthread_t()
      _ = pthread_create(&thread, &attr, { runPollerThread($0) }, context)
    #endif
  }

  fileprivate func runLoop() {
    while true {
      let due: [@Sendable () -> Void] = self.state.withLock { state, condition in
        while state.entries.isEmpty {
          condition.wait()
        }
        let now = MonotonicInstant.now()
        var due = [@Sendable () -> Void]()
        var earliest = MonotonicInstant.distantFuture
        for (id, entry) in state.entries {
          if entry.nextDeadline <= now {
            due.append(entry.check)
            state.entries[id]?.nextDeadline = now.advanced(byNanoseconds: entry.intervalNanos)
          } else if entry.nextDeadline < earliest {
            earliest = entry.nextDeadline
          }
        }
        if due.isEmpty {
          condition.wait(until: earliest, now: now)
        }
        return due
      }
      for check in due { check() }
    }
  }
}

private func runPollerThread(_ pointer: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
  guard let pointer else { return nil }
  Unmanaged<ExternalChangePoller>.fromOpaque(pointer).takeUnretainedValue().runLoop()
  return nil
}
