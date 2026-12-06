#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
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
      waitOnMonotonicCondition(self.cond, mutex: self.mutex, until: deadline, now: now)
    }

    func signal() {
      _ = pthread_cond_signal(self.cond)
    }

    func broadcast() {
      _ = pthread_cond_broadcast(self.cond)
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
    initializeMonotonicCondition(self.cond)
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
