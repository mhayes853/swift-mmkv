#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// A point on a monotonic clock that never moves backwards across wall-clock adjustments.
struct MonotonicInstant: Comparable, Sendable {
  let nanoseconds: UInt64

  static let distantFuture = Self(nanoseconds: .max)

  static func now() -> Self {
    var ts = timespec()
    #if canImport(Darwin)
      clock_gettime(CLOCK_UPTIME_RAW, &ts)
    #else
      clock_gettime(CLOCK_MONOTONIC, &ts)
    #endif
    return Self(nanoseconds: UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec))
  }

  func advanced(byNanoseconds delta: UInt64) -> Self {
    let (value, overflow) = self.nanoseconds.addingReportingOverflow(delta)
    return Self(nanoseconds: overflow ? .max : value)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.nanoseconds < rhs.nanoseconds
  }
}

extension Duration {
  /// This duration in nanoseconds, clamped to `[minimum, Int32.max seconds]`.
  func clampedNanoseconds(minimum: Duration) -> UInt64 {
    let clamped = max(self, minimum)
    let (seconds, attoseconds) = clamped.components
    let maxSeconds = Int64(Int32.max)
    guard seconds < maxSeconds else { return UInt64(maxSeconds) * 1_000_000_000 }
    let minComponents = minimum.components
    let minNanos = max(
      minComponents.seconds * 1_000_000_000 + minComponents.attoseconds / 1_000_000_000,
      0
    )
    return UInt64(max(seconds * 1_000_000_000 + attoseconds / 1_000_000_000, minNanos))
  }
}

/// Initializes `condition` so ``waitOnMonotonicCondition(_:mutex:until:now:)`` uses a monotonic
/// clock.
func initializeMonotonicCondition(_ condition: UnsafeMutablePointer<pthread_cond_t>) {
  #if canImport(Darwin)
    pthread_cond_init(condition, nil)
  #else
    var attr = pthread_condattr_t()
    pthread_condattr_init(&attr)
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC)
    pthread_cond_init(condition, &attr)
    pthread_condattr_destroy(&attr)
  #endif
}

/// Waits on `condition` (initialized with ``initializeMonotonicCondition(_:)``) with `mutex`
/// held until `deadline` or a signal.
func waitOnMonotonicCondition(
  _ condition: UnsafeMutablePointer<pthread_cond_t>,
  mutex: UnsafeMutablePointer<pthread_mutex_t>,
  until deadline: MonotonicInstant,
  now: MonotonicInstant
) {
  let maxSeconds = UInt64(Int32.max)
  #if canImport(Darwin)
    let waitNanos =
      deadline.nanoseconds > now.nanoseconds ? deadline.nanoseconds - now.nanoseconds : 1
    let seconds = min(waitNanos / 1_000_000_000, maxSeconds)
    let nanos = seconds == maxSeconds ? 0 : waitNanos % 1_000_000_000
    var relative = timespec(tv_sec: Int(seconds), tv_nsec: Int(nanos))
    _ = pthread_cond_timedwait_relative_np(condition, mutex, &relative)
  #else
    let clamped = min(deadline.nanoseconds, maxSeconds * 1_000_000_000)
    var absolute = timespec(
      tv_sec: Int(clamped / 1_000_000_000),
      tv_nsec: Int(clamped % 1_000_000_000)
    )
    _ = pthread_cond_timedwait(condition, mutex, &absolute)
  #endif
}
