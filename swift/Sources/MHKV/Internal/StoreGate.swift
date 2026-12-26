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

/// Lets a store's operations through until the store is suspended or closed, and tells a
/// suspension or a closure when the operations already under way have finished.
///
/// An operation enters the gate before it touches the store's instance and leaves once it is
/// done with it. So after ``suspend()`` returns nothing holds the store's file lock, and a
/// closed store's instance is only freed once nothing is using it.
///
/// Every read and write passes through, so entering and leaving are one atomic addition and
/// one atomic load each. The mutex and the condition are only for a suspension or a closure,
/// and for an operation that enters or leaves while one is under way.
///
/// While the gate has an ``ExpiringActivity``, each operation that is not inside another of its
/// thread's runs inside it, so the process is not suspended while that operation holds the file
/// lock. An operation the activity cannot keep the process running for is turned away, as if
/// the store were suspended.
final class StoreGate: @unchecked Sendable {
  /// What ``enter()`` hands back for ``leave(_:)``.
  enum Pass {
    /// The operation is counted among those under way.
    case counted
    /// The operation is counted, and joined this activity, which it must leave.
    case joined(ExpiringActivity)
    /// The operation is inside one of the calling thread's own, which is counted.
    case inside
  }

  private static let turningAwayBit: Int64 = 1 << 0
  private static let hasActivityBit: Int64 = 1 << 1

  /// Contiguous atomic counters: `[0]` = operations under way, `[1]` = flags (`turningAwayBit` |
  /// `hasActivityBit`). Combining the flags lets `enter()` check both in one atomic load.
  private let counters: UnsafeMutablePointer<Int64>
  private var underWay: UnsafeMutablePointer<Int64> { self.counters }
  private var flags: UnsafeMutablePointer<Int64> { self.counters + 1 }
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let didChange: UnsafeMutablePointer<pthread_cond_t>
  // Guarded by the mutex.
  private var hasSuspended = false
  private var hasClosed = false
  /// Frees the store's instance. Set when the store is closed, and taken by whichever thread
  /// finds the gate empty first.
  private var free: (() -> Void)?
  private var hasFreed = false
  private var activity: ExpiringActivity?

  init() {
    self.counters = .allocate(capacity: 2)
    self.counters.initialize(repeating: 0, count: 2)
    self.mutex = .allocate(capacity: 1)
    self.didChange = .allocate(capacity: 1)
    pthread_mutex_init(self.mutex, nil)
    pthread_cond_init(self.didChange, nil)
  }

  deinit {
    pthread_cond_destroy(self.didChange)
    pthread_mutex_destroy(self.mutex)
    self.didChange.deallocate()
    self.mutex.deallocate()
    self.counters.deallocate()
  }

  /// Updates the atomic flags word from the mutex-protected state. Called with `mutex` held.
  private func updateFlagsLocked() {
    var value: Int64 = 0
    if self.hasSuspended || self.hasClosed { value |= Self.turningAwayBit }
    if self.activity != nil { value |= Self.hasActivityBit }
    mhkv_atomic_store(self.flags, value)
  }

  /// Whether the gate is suspended. A closed gate is not: it cannot be resumed.
  var isSuspended: Bool {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    return self.hasSuspended && !self.hasClosed
  }

  var isClosed: Bool {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    return self.hasClosed
  }

  /// Runs the operations that begin from now on inside `activity`, or directly if it is `nil`.
  func setActivity(_ activity: ExpiringActivity?) {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    self.activity = activity
    self.updateFlagsLocked()
  }

  /// Stops running operations inside `activity`, unless the gate has another activity by now.
  ///
  /// - Returns: Whether `activity` was the gate's active activity and was removed.
  @discardableResult
  func removeActivity(_ activity: ExpiringActivity) -> Bool {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    guard self.activity === activity else { return false }
    self.activity = nil
    self.updateFlagsLocked()
    return true
  }

  /// Begins an operation that runs none of the caller's code.
  ///
  /// An operation inside one of the calling thread's scopes is always let through, because the
  /// scope cannot finish otherwise, and would leave the store with part of what it meant to
  /// write.
  ///
  /// - Returns: `nil` if the operation is turned away. Otherwise it may go ahead, and must hand
  ///   what is returned to ``leave(_:)`` when done.
  @inline(__always)
  func enter() -> Pass? {
    // Counted before looking, so that a suspension or a closure that has not seen this
    // operation is seen by it.
    mhkv_atomic_add(self.underWay, 1)
    let flags = mhkv_atomic_load(self.flags)
    if flags == 0 {
      return .counted
    }
    return self.enterSlow(flags: flags)
  }

  @inline(never)
  private func enterSlow(flags: Int64) -> Pass? {
    if flags & Self.turningAwayBit == 0 {
      // The activity a scope of this thread joined already covers the operation.
      return ThreadGateScopes.current.isInside(self) ? .counted : self.joinActivity()
    }
    self.uncount()
    return ThreadGateScopes.current.isInside(self) ? .inside : nil
  }

  /// Joins the gate's activity, if it still has one, on behalf of an operation that has been
  /// counted. A suspension waits for the operation meanwhile.
  ///
  /// - Returns: `nil`, having taken back the operation's count, if the activity cannot keep the
  ///   process running.
  private func joinActivity() -> Pass? {
    pthread_mutex_lock(self.mutex)
    let activity = self.activity
    pthread_mutex_unlock(self.mutex)
    guard let activity else { return .counted }
    // Starting an activity can wait on the system, so it happens outside the mutex.
    guard activity.enter() else {
      self.uncount()
      return nil
    }
    return .joined(activity)
  }

  /// Begins an operation that runs the caller's code, which may begin operations of its own,
  /// and may suspend or close the store.
  ///
  /// A scope is left on the thread that entered it. One that `isHeldAcrossCalls` is left by a
  /// later call, which ``isInScopeHeldAcrossCalls`` tells whether there is anything for.
  ///
  /// - Returns: Whether the scope was entered, and must be left with
  ///   ``leaveScope(isHeldAcrossCalls:)``.
  func enterScope(isHeldAcrossCalls: Bool = false) -> Bool {
    let scopes = ThreadGateScopes.current
    if scopes.isInside(self) {
      scopes.enter(self, isHeldAcrossCalls: isHeldAcrossCalls)
      return true
    }
    // A thread's scopes are counted once, by the outermost.
    mhkv_atomic_add(self.underWay, 1)
    let flags = mhkv_atomic_load(self.flags)
    guard flags & Self.turningAwayBit == 0 else {
      self.uncount()
      return false
    }
    guard let pass = flags & Self.hasActivityBit != 0 ? self.joinActivity() : .counted else {
      return false
    }
    scopes.enter(self, pass: pass, isHeldAcrossCalls: isHeldAcrossCalls)
    return true
  }

  /// Ends an operation that ``enter()`` let through.
  @inline(__always)
  func leave(_ pass: Pass) {
    if case .counted = pass {
      self.decrementUnderWay()
      return
    }
    self.leaveSlow(pass)
  }

  @inline(never)
  private func leaveSlow(_ pass: Pass) {
    guard case .joined(let activity) = pass else { return }
    self.decrementUnderWay()
    activity.leave()
  }

  @inline(__always)
  private func decrementUnderWay() {
    mhkv_atomic_add(self.underWay, -1)
    if mhkv_atomic_load(self.flags) & Self.turningAwayBit != 0 {
      self.didUncount()
    }
  }

  /// Ends a scope that ``enterScope(isHeldAcrossCalls:)`` let through, with the same argument.
  func leaveScope(isHeldAcrossCalls: Bool = false) {
    self.leave(ThreadGateScopes.current.leave(self, isHeldAcrossCalls: isHeldAcrossCalls))
  }

  /// Whether the calling thread is in a scope that it entered to hold across calls, and has
  /// not left.
  var isInScopeHeldAcrossCalls: Bool {
    ThreadGateScopes.current.isInsideScopeHeldAcrossCalls(of: self)
  }

  /// Takes back the count of an operation that was turned away.
  private func uncount() {
    mhkv_atomic_add(self.underWay, -1)
    self.didUncount()
  }

  /// Tells a suspension or a closure that may be waiting that an operation has finished.
  private func didUncount() {
    pthread_mutex_lock(self.mutex)
    pthread_cond_broadcast(self.didChange)
    let free = self.takeFreeIfEmpty()
    pthread_mutex_unlock(self.mutex)
    self.run(free)
  }

  /// Turns new operations away, and waits for those other threads have under way.
  ///
  /// Called from inside a scope of the calling thread, this waits for nothing. The scope goes on
  /// holding the file lock until it finishes, and operations other threads already have under way
  /// may take it after that.
  func suspend() {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    guard !self.hasClosed else { return }
    self.hasSuspended = true
    self.updateFlagsLocked()
    self.waitForOtherThreads()
  }

  /// Waits for the operations other threads have under way, if the gate is suspended, as
  /// ``suspend()`` does. A call to that from inside a scope left them to finish.
  func waitForSuspension() {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    guard !self.hasClosed else { return }
    self.waitForOtherThreads()
  }

  /// Lets operations through again.
  ///
  /// - Returns: Whether the gate was suspended.
  func resume() -> Bool {
    pthread_mutex_lock(self.mutex)
    defer { pthread_mutex_unlock(self.mutex) }
    guard !self.hasClosed, self.hasSuspended else { return false }
    self.hasSuspended = false
    self.updateFlagsLocked()
    // Operations no longer tell a suspension that they have finished, so it stops waiting.
    pthread_cond_broadcast(self.didChange)
    return true
  }

  /// Turns new operations away for good, waits for those other threads have under way, and
  /// then runs `free`, which may free what the operations were using.
  ///
  /// `free` runs once, however many times the gate is closed, and every call returns after it
  /// has run. The exception is a call from a thread that is in the middle of a scope, which waits
  /// for nothing: `free` runs when the last operation under way leaves the gate.
  ///
  /// - Returns: Whether this call closed the gate, rather than finding it closed.
  func close(_ free: @escaping () -> Void) -> Bool {
    pthread_mutex_lock(self.mutex)
    let didClose = !self.hasClosed
    if didClose {
      self.hasClosed = true
      self.free = free
      self.updateFlagsLocked()
    }
    self.waitForOtherThreads()
    let free = self.takeFreeIfEmpty()
    while free == nil, !self.hasFreed, !ThreadGateScopes.current.isInside(self) {
      pthread_cond_wait(self.didChange, self.mutex)
    }
    pthread_mutex_unlock(self.mutex)
    self.run(free)
    return didClose
  }

  /// Called with the mutex held. Returns once nothing is under way, or once operations are let
  /// through again.
  ///
  /// A thread inside a scope does not wait. The scope may hold the store's lock, and the
  /// operations of other threads may be waiting for that lock.
  private func waitForOtherThreads() {
    guard !ThreadGateScopes.current.isInside(self) else { return }
    while self.hasSuspended || self.hasClosed, mhkv_atomic_load(self.underWay) > 0 {
      pthread_cond_wait(self.didChange, self.mutex)
    }
  }

  /// Called with the mutex held.
  private func takeFreeIfEmpty() -> (() -> Void)? {
    guard let free = self.free, mhkv_atomic_load(self.underWay) == 0 else { return nil }
    self.free = nil
    return free
  }

  private func run(_ free: (() -> Void)?) {
    guard let free else { return }
    free()
    pthread_mutex_lock(self.mutex)
    self.hasFreed = true
    pthread_cond_broadcast(self.didChange)
    pthread_mutex_unlock(self.mutex)
  }
}

/// The gates the current thread has a scope inside, how many scopes deep it is in each, how
/// many of those it holds across calls, and the pass the outermost scope took.
///
/// Each thread has its own, so a thread reads and writes it without a lock.
private final class ThreadGateScopes {
  private var depths = [
    (
      gate: ObjectIdentifier, depth: Int, heldAcrossCalls: Int, pass: StoreGate.Pass
    )
  ]()

  static var current: ThreadGateScopes {
    if let pointer = pthread_getspecific(threadGateScopesKey) {
      return Unmanaged<ThreadGateScopes>.fromOpaque(pointer).takeUnretainedValue()
    }
    let scopes = ThreadGateScopes()
    pthread_setspecific(threadGateScopesKey, Unmanaged.passRetained(scopes).toOpaque())
    return scopes
  }

  func isInside(_ gate: StoreGate) -> Bool {
    self.index(of: gate) != nil
  }

  func isInsideScopeHeldAcrossCalls(of gate: StoreGate) -> Bool {
    self.index(of: gate).map { self.depths[$0].heldAcrossCalls > 0 } ?? false
  }

  func enter(_ gate: StoreGate, pass: StoreGate.Pass = .inside, isHeldAcrossCalls: Bool) {
    let held = isHeldAcrossCalls ? 1 : 0
    if let index = self.index(of: gate) {
      self.depths[index].depth += 1
      self.depths[index].heldAcrossCalls += held
    } else {
      self.depths.append((ObjectIdentifier(gate), 1, held, pass))
    }
  }

  /// - Returns: The pass the outermost scope in `gate` took if this was it, or
  ///   ``StoreGate/Pass/inside`` otherwise.
  func leave(_ gate: StoreGate, isHeldAcrossCalls: Bool) -> StoreGate.Pass {
    guard let index = self.index(of: gate) else { return .inside }
    self.depths[index].depth -= 1
    if isHeldAcrossCalls {
      self.depths[index].heldAcrossCalls -= 1
    }
    guard self.depths[index].depth == 0 else { return .inside }
    return self.depths.remove(at: index).pass
  }

  private func index(of gate: StoreGate) -> Int? {
    let gate = ObjectIdentifier(gate)
    return self.depths.firstIndex { $0.gate == gate }
  }
}

private func releaseThreadGateScopes(_ pointer: UnsafeMutableRawPointer?) {
  guard let pointer else { return }
  Unmanaged<ThreadGateScopes>.fromOpaque(pointer).release()
}

private let threadGateScopesKey: pthread_key_t = {
  var key = pthread_key_t()
  // The platforms differ over whether the pointer is optional, which `$0` leaves to them.
  pthread_key_create(&key) { releaseThreadGateScopes($0) }
  return key
}()
