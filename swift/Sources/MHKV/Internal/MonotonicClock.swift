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

/// A point on a monotonic clock that never moves backwards across wall-clock adjustments.
struct MonotonicInstant: Comparable, Sendable {
  let nanoseconds: UInt64

  static let distantFuture = Self(nanoseconds: .max)

  static func now() -> Self {
    #if canImport(Darwin)
      Self(nanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    #else
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      return Self(nanoseconds: UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec))
    #endif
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
    let (seconds, attoseconds) = max(self, minimum).components
    guard seconds < Int64(Int32.max) else { return UInt64(Int32.max) * 1_000_000_000 }
    return UInt64(max(seconds * 1_000_000_000 + attoseconds / 1_000_000_000, 0))
  }
}
