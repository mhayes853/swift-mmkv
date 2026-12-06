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
final class ExternalChangePoller: @unchecked Sendable {
  static let shared = ExternalChangePoller()

  private struct Entry {
    let intervalNanos: UInt64
    var nextDeadline: MonotonicInstant
    let check: @Sendable () -> Void
  }

  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let cond: UnsafeMutablePointer<pthread_cond_t>
  // Guarded by `mutex`.
  private var nextID: UInt64 = 1
  private var entries = [UInt64: Entry]()
  private var hasStartedThread = false

  private init() {
    self.mutex = .allocate(capacity: 1)
    self.cond = .allocate(capacity: 1)
    pthread_mutex_init(self.mutex, nil)
    initializeMonotonicCondition(self.cond)
  }

  deinit {
    pthread_cond_destroy(self.cond)
    pthread_mutex_destroy(self.mutex)
    self.cond.deallocate()
    self.mutex.deallocate()
  }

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
    pthread_mutex_lock(self.mutex)
    let id = self.nextID
    self.nextID = self.nextID == .max ? 1 : self.nextID + 1
    self.entries[id] = Entry(
      intervalNanos: intervalNanos,
      nextDeadline: now.advanced(byNanoseconds: intervalNanos),
      check: check
    )
    if !self.hasStartedThread {
      self.hasStartedThread = true
      self.startThread()
    }
    pthread_cond_signal(self.cond)
    pthread_mutex_unlock(self.mutex)
    return MMKVSubscription { self.remove(id) }
  }

  private func remove(_ id: UInt64) {
    pthread_mutex_lock(self.mutex)
    if self.entries.removeValue(forKey: id) != nil {
      pthread_cond_signal(self.cond)
    }
    pthread_mutex_unlock(self.mutex)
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
    pthread_mutex_lock(self.mutex)
    while true {
      while self.entries.isEmpty {
        pthread_cond_wait(self.cond, self.mutex)
      }
      let now = MonotonicInstant.now()
      var due = [@Sendable () -> Void]()
      var earliest = MonotonicInstant.distantFuture
      for (id, entry) in self.entries {
        if entry.nextDeadline <= now {
          due.append(entry.check)
          self.entries[id]?.nextDeadline = now.advanced(byNanoseconds: entry.intervalNanos)
        } else if entry.nextDeadline < earliest {
          earliest = entry.nextDeadline
        }
      }
      if !due.isEmpty {
        pthread_mutex_unlock(self.mutex)
        for check in due { check() }
        pthread_mutex_lock(self.mutex)
      } else {
        waitOnMonotonicCondition(self.cond, mutex: self.mutex, until: earliest, now: now)
      }
    }
  }
}

private func runPollerThread(_ pointer: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
  guard let pointer else { return nil }
  Unmanaged<ExternalChangePoller>.fromOpaque(pointer).takeUnretainedValue().runLoop()
  return nil
}
