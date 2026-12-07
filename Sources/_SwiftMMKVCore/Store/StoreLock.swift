import CSwiftMMKVCrypto

/// A recursive lock that owns the state it protects, and hands it out as one `inout` access at a
/// time.
///
/// The state can only be reached through ``withLock(_:)``, so every access to it is made with the
/// lock held, and inside the closure the compiler checks exclusivity statically, as it does for
/// any `inout` argument. The lock header and state live together in one contiguous allocation, so
/// no access is checked at run time and every operation follows one pointer.
///
/// The lock is recursive, because a store's exclusive lock (``lock()``) is held across calls that
/// each take it again. What must not happen is a second access while one is open, which would
/// give the same thread two `inout`s to the state: ``withLock(_:)`` stops the process if it is
/// called from inside another ``withLock(_:)`` on the same lock.
package final class StoreLock<State: ~Copyable>: @unchecked Sendable {
  private let lockPtr: UnsafeMutablePointer<swiftmmkv_recursive_lock>
  private let statePtr: UnsafeMutablePointer<State>

  package init(_ state: consuming State) {
    let headerSize = MemoryLayout<swiftmmkv_recursive_lock>.size
    let headerAlignment = MemoryLayout<swiftmmkv_recursive_lock>.alignment
    let stateAlignment = max(1, MemoryLayout<State>.alignment)
    let stateOffset = (headerSize + stateAlignment - 1) & ~(stateAlignment - 1)
    let totalSize = max(1, stateOffset + MemoryLayout<State>.size)
    let totalAlignment = max(headerAlignment, stateAlignment)
    let raw = UnsafeMutableRawPointer.allocate(byteCount: totalSize, alignment: totalAlignment)
    let lockPtr = raw.assumingMemoryBound(to: swiftmmkv_recursive_lock.self)
    swiftmmkv_recursive_lock_init(lockPtr)
    let statePtr = (raw + stateOffset).assumingMemoryBound(to: State.self)
    statePtr.initialize(to: state)
    self.lockPtr = lockPtr
    self.statePtr = statePtr
  }

  deinit {
    self.statePtr.deinitialize(count: 1)
    swiftmmkv_recursive_lock_destroy(self.lockPtr)
    UnsafeMutableRawPointer(self.lockPtr).deallocate()
  }

  /// Runs `body` with the state, holding the lock.
  @inline(__always)
  package func withLock<R, E: Error>(_ body: (inout State) throws(E) -> R) throws(E) -> R {
    let token = swiftmmkv_recursive_lock_enter(self.lockPtr)
    precondition(token != 0, "a store's state was reached again while in use")
    defer { swiftmmkv_recursive_lock_leave(self.lockPtr, token) }
    return try body(&self.statePtr.pointee)
  }

  /// Takes the lock without reaching the state, so that this thread's ``withLock(_:)`` calls run
  /// and other threads' wait until ``unlock()``.
  @inline(__always)
  package func lock() {
    swiftmmkv_recursive_lock_lock(self.lockPtr)
  }

  /// Takes the lock as ``lock()`` does, but only if no other thread holds it.
  @inline(__always)
  package func tryLock() -> Bool {
    swiftmmkv_recursive_lock_trylock(self.lockPtr)
  }

  /// Runs `body` with the state if the lock is free and the state is not already in use.
  ///
  /// - Returns: The result of `body`, or `nil` if another thread holds the lock or the current
  ///   thread is already inside ``withLock(_:)``.
  @inline(__always)
  package func tryWithLock<R, E: Error>(_ body: (inout State) throws(E) -> R) throws(E) -> R? {
    let token = swiftmmkv_recursive_lock_try_enter(self.lockPtr)
    guard token != 0 else { return nil }
    defer { swiftmmkv_recursive_lock_leave(self.lockPtr, token) }
    return try body(&self.statePtr.pointee)
  }

  @inline(__always)
  package func unlock() {
    swiftmmkv_recursive_lock_unlock(self.lockPtr)
  }
}
