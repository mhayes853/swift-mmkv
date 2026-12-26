import CMHKVCrypto

#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import WASILibc
#endif

/// A mutex paired with a monotonic condition variable and the state they protect, so every access
/// to the state and every wait or signal happens with the mutex held.
struct ConditionLock<Value: ~Copyable>: ~Copyable {
  /// Operations on the condition variable, valid only while inside ``withLock(_:)``.
  struct Condition: ~Copyable {
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    private let cond: UnsafeMutablePointer<pthread_cond_t>

    fileprivate init(
      mutex: UnsafeMutablePointer<pthread_mutex_t>,
      cond: UnsafeMutablePointer<pthread_cond_t>
    ) {
      self.mutex = mutex
      self.cond = cond
    }

    func wait() {
      _ = pthread_cond_wait(self.cond, self.mutex)
    }

    func wait(until deadline: MonotonicInstant, now: MonotonicInstant) {
      let maxSeconds = UInt64(Int32.max)
      #if canImport(Darwin)
        let waitNanos =
          deadline.nanoseconds > now.nanoseconds ? deadline.nanoseconds - now.nanoseconds : 1
        let seconds = min(waitNanos / 1_000_000_000, maxSeconds)
        let nanos = seconds == maxSeconds ? 0 : waitNanos % 1_000_000_000
        var relative = timespec(tv_sec: Int(seconds), tv_nsec: Int(nanos))
        _ = pthread_cond_timedwait_relative_np(self.cond, self.mutex, &relative)
      #else
        let clamped = min(deadline.nanoseconds, maxSeconds * 1_000_000_000)
        var absolute = timespec(
          tv_sec: time_t(clamped / 1_000_000_000),
          tv_nsec: Int(clamped % 1_000_000_000)
        )
        _ = pthread_cond_timedwait(self.cond, self.mutex, &absolute)
      #endif
    }

    func signal() {
      _ = pthread_cond_signal(self.cond)
    }
  }

  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let cond: UnsafeMutablePointer<pthread_cond_t>
  private let storage: UnsafeMutablePointer<Value>

  init(_ value: consuming sending Value) {
    self.mutex = .allocate(capacity: 1)
    self.cond = .allocate(capacity: 1)
    self.storage = .allocate(capacity: 1)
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
    self.storage.initialize(to: value)
  }

  deinit {
    self.storage.deinitialize(count: 1)
    pthread_cond_destroy(self.cond)
    pthread_mutex_destroy(self.mutex)
    self.storage.deallocate()
    self.cond.deallocate()
    self.mutex.deallocate()
  }

  borrowing func withLock<Result: ~Copyable, E: Error>(
    _ body: (inout sending Value, borrowing Condition) throws(E) -> sending Result
  ) throws(E) -> sending Result {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    let condition = Condition(mutex: self.mutex, cond: self.cond)
    return try body(&self.storage.pointee, condition)
  }
}

extension ConditionLock: @unchecked Sendable where Value: ~Copyable {}
