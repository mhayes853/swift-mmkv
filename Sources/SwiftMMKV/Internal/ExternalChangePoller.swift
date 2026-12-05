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
    var nextDeadlineNanos: UInt64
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
    #if canImport(Darwin)
      pthread_cond_init(self.cond, nil)
    #else
      var attr = pthread_condattr_t()
      pthread_condattr_init(&attr)
      pthread_condattr_setclock(&attr, CLOCK_MONOTONIC)
      pthread_cond_init(self.cond, &attr)
      pthread_condattr_destroy(&attr)
    #endif
  }

  deinit {
    pthread_cond_destroy(self.cond)
    pthread_mutex_destroy(self.mutex)
    self.cond.deallocate()
    self.mutex.deallocate()
  }

  /// Registers `check` to run every `interval`, returning a handle for ``remove(_:)``.
  func add(interval: Duration, check: @escaping @Sendable () -> Void) -> UInt64 {
    let intervalNanos = Self.nanoseconds(for: interval)
    let now = Self.monotonicNowNanos()
    pthread_mutex_lock(self.mutex)
    let id = self.nextID
    self.nextID &+= 1
    if self.nextID == 0 { self.nextID = 1 }
    self.entries[id] = Entry(
      intervalNanos: intervalNanos,
      nextDeadlineNanos: now &+ intervalNanos,
      check: check
    )
    if !self.hasStartedThread {
      self.hasStartedThread = true
      self.startThread()
    }
    pthread_cond_signal(self.cond)
    pthread_mutex_unlock(self.mutex)
    return id
  }

  /// Unregisters the entry `id` returned by ``add(interval:check:)``.
  ///
  /// Does not wait for an in-flight `check` on the poller thread, so it is safe to call from
  /// inside `check` itself (for example, cancelling a subscription or closing a store from a
  /// listener). Callers rely on ``StoreGate`` to drain in-flight checks on suspend or close.
  func remove(_ id: UInt64) {
    pthread_mutex_lock(self.mutex)
    let removed = self.entries.removeValue(forKey: id)
    if removed != nil {
      pthread_cond_signal(self.cond)
    }
    pthread_mutex_unlock(self.mutex)
  }

  private func startThread() {
    var attr = pthread_attr_t()
    pthread_attr_init(&attr)
    pthread_attr_setdetachstate(&attr, Int32(PTHREAD_CREATE_DETACHED))
    let context = Unmanaged.passUnretained(self).toOpaque()
    #if canImport(Darwin)
      var thread: pthread_t?
      _ = pthread_create(
        &thread,
        &attr,
        { pointer in
          Unmanaged<ExternalChangePoller>.fromOpaque(pointer).takeUnretainedValue().runLoop()
          return nil
        },
        context
      )
    #else
      var thread = pthread_t()
      _ = pthread_create(
        &thread,
        &attr,
        { pointer in
          guard let pointer else { return nil }
          Unmanaged<ExternalChangePoller>.fromOpaque(pointer).takeUnretainedValue().runLoop()
          return nil
        },
        context
      )
    #endif
    pthread_attr_destroy(&attr)
  }

  private func runLoop() {
    pthread_mutex_lock(self.mutex)
    while true {
      while self.entries.isEmpty {
        pthread_cond_wait(self.cond, self.mutex)
      }
      let now = Self.monotonicNowNanos()
      var due = [@Sendable () -> Void]()
      var earliest: UInt64 = .max
      for (id, entry) in self.entries {
        if entry.nextDeadlineNanos <= now {
          due.append(entry.check)
          let next = now.addingReportingOverflow(entry.intervalNanos)
          let nextDeadline = next.overflow ? UInt64.max : next.partialValue
          self.entries[id]?.nextDeadlineNanos = nextDeadline
          if nextDeadline < earliest {
            earliest = nextDeadline
          }
        } else if entry.nextDeadlineNanos < earliest {
          earliest = entry.nextDeadlineNanos
        }
      }
      if !due.isEmpty {
        pthread_mutex_unlock(self.mutex)
        for check in due {
          check()
        }
        pthread_mutex_lock(self.mutex)
        continue
      }
      let waitNanos = earliest > now ? earliest - now : 1
      self.waitLocked(forNanoseconds: waitNanos, deadlineNanos: earliest)
    }
  }

  private func waitLocked(forNanoseconds waitNanos: UInt64, deadlineNanos: UInt64) {
    let maxSeconds = UInt64(Int32.max)
    #if canImport(Darwin)
      let seconds = min(waitNanos / 1_000_000_000, maxSeconds)
      let nanos = seconds == maxSeconds ? 0 : waitNanos % 1_000_000_000
      var relative = timespec(tv_sec: Int(seconds), tv_nsec: Int(nanos))
      _ = pthread_cond_timedwait_relative_np(self.cond, self.mutex, &relative)
    #else
      let clampedDeadline = min(deadlineNanos, maxSeconds * 1_000_000_000)
      var absolute = timespec(
        tv_sec: Int(clampedDeadline / 1_000_000_000),
        tv_nsec: Int(clampedDeadline % 1_000_000_000)
      )
      _ = pthread_cond_timedwait(self.cond, self.mutex, &absolute)
    #endif
  }

  private static func monotonicNowNanos() -> UInt64 {
    var ts = timespec()
    #if canImport(Darwin)
      clock_gettime(CLOCK_UPTIME_RAW, &ts)
    #else
      clock_gettime(CLOCK_MONOTONIC, &ts)
    #endif
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  private static func nanoseconds(for duration: Duration) -> UInt64 {
    let clamped = max(duration, MMKVConfiguration.ExternalChanges.minimumPollInterval)
    let (seconds, attoseconds) = clamped.components
    let maxSeconds = Int64(Int32.max)
    if seconds >= maxSeconds {
      return UInt64(maxSeconds) * 1_000_000_000
    }
    let total = seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    return UInt64(max(total, 1_000_000))
  }
}
