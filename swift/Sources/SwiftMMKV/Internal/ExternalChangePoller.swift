/// One shared background thread that polls every subscribed multi-process store whose
/// configuration enables polling, and runs one-shot delayed tasks (such as coalesced Linux/Android
/// change notifications).
///
/// The thread is created lazily when the first task is registered, sleeps with zero CPU usage when
/// idle, and uses a monotonic clock so wall-clock jumps never stall or flood it.
final class ExternalChangePoller: Sendable {
  static let shared = ExternalChangePoller()

  private struct Entry: Sendable {
    let intervalNanos: UInt64
    var nextDeadline: MonotonicInstant
    let check: @Sendable () -> Void
  }

  private struct OneShot: Sendable {
    let deadline: MonotonicInstant
    let action: @Sendable () -> Void
  }

  private struct State: Sendable {
    var nextID: UInt64 = 1
    var entries = [UInt64: Entry]()
    var oneShots = [OneShot]()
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
      self.startThreadIfNeeded(&state)
      condition.signal()
      return id
    }
    return MMKVSubscription { self.remove(id) }
  }

  /// Runs `action` once at or after `deadline` on the shared background thread.
  func schedule(at deadline: MonotonicInstant, _ action: @escaping @Sendable () -> Void) {
    self.state.withLock { state, condition in
      state.oneShots.append(OneShot(deadline: deadline, action: action))
      self.startThreadIfNeeded(&state)
      condition.signal()
    }
  }

  private func startThreadIfNeeded(_ state: inout State) {
    if !state.hasStartedThread {
      state.hasStartedThread = startDetachedThread { self.runLoop() }
    }
  }

  private func remove(_ id: UInt64) {
    self.state.withLock { state, condition in
      if state.entries.removeValue(forKey: id) != nil {
        condition.signal()
      }
    }
  }

  private func runLoop() {
    while true {
      let due: [@Sendable () -> Void] = self.state.withLock { state, condition in
        while state.entries.isEmpty && state.oneShots.isEmpty {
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
        if !state.oneShots.isEmpty {
          var remaining = [OneShot]()
          for item in state.oneShots {
            if item.deadline <= now {
              due.append(item.action)
            } else {
              remaining.append(item)
              if item.deadline < earliest {
                earliest = item.deadline
              }
            }
          }
          state.oneShots = remaining
        }
        if due.isEmpty {
          condition.wait(until: earliest, now: now)
        }
        return due
      }
      for action in due { action() }
    }
  }
}
