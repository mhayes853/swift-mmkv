import CSwiftMMKVCore

/// The listeners and pending notifications of one underlying MMKV instance.
///
/// An engine hands back the same instance for every open of a directory and identifier, so this
/// is shared by every ``MMKVStore`` over that instance.
final class MMKVStoreState: @unchecked Sendable {
  /// Called with one batch of changes. Changes that are held back while the store is locked
  /// arrive once it is unlocked.
  typealias Listener = @Sendable (MMKVStore.ChangeBatch.Kind) -> Void

  private static let hasListenersBit: Int64 = 1 << 0
  private static let hasPendingBit: Int64 = 1 << 1
  private static let isDeferredBit: Int64 = 1 << 2
  private static let hasPendingExternalPostBit: Int64 = 1 << 3

  private struct Registrations: Sendable {
    var nextIdentifier: UInt64 = 0
    var listeners = [UInt64: Listener]() {
      didSet { self.listenerList = Array(self.listeners.values) }
    }
    /// The listeners, kept as an array so that telling them copies nothing.
    private(set) var listenerList = [Listener]()
    /// The changes held back while the store is locked, and the external changes the engine
    /// noticed during an operation that has not yet delivered them.
    var pending = ChangeQueue()
    var deferralDepth = 0
    /// Whether a local write occurred while changes were deferred and still needs a
    /// cross-process push notification once unlocked.
    var hasPendingExternalPost = false

    var activeFlags: Int64 {
      var flags: Int64 = 0
      if !self.listeners.isEmpty { flags |= MMKVStoreState.hasListenersBit }
      if !self.pending.isEmpty { flags |= MMKVStoreState.hasPendingBit }
      if self.deferralDepth > 0 { flags |= MMKVStoreState.isDeferredBit }
      if self.hasPendingExternalPost { flags |= MMKVStoreState.hasPendingExternalPostBit }
      return flags
    }

    mutating func recordExternalPost(if isLocalWrite: Bool) -> Bool {
      guard self.deferralDepth == 0 else {
        if isLocalWrite { self.hasPendingExternalPost = true }
        return false
      }
      let shouldPost = isLocalWrite || self.hasPendingExternalPost
      self.hasPendingExternalPost = false
      return shouldPost
    }
  }

  let id: MMKVStore.ID
  /// Turns operations away while the store is suspended, and once it is closed.
  let gate = StoreGate()
  /// A single-process store takes no file lock, so it has nothing to suspend.
  let canSuspend: Bool
  /// Coordinates automatic external-change detection and cross-process write notifications for
  /// a multi-process Swift-engine store.
  let externalChanges: StoreExternalChangeCoordinator?
  /// Shared by every store over the instance, so that suspending one tells the observers of
  /// them all. A registrar tells observers apart by key path, and not by which store was read.
  let observationRegistrar = _ObservationRegistrar()
  private let registrations = Lock(Registrations())
  /// Atomic mirror of `Registrations.activeFlags`, updated under `registrations` so that
  /// operations with no listeners, no deferral, and no pending changes skip the mutex.
  private let activeFlags: UnsafeMutablePointer<Int64>

  private init(
    id: MMKVStore.ID,
    isMultiProcess: Bool,
    externalChanges: StoreExternalChangeCoordinator?
  ) {
    self.id = id
    self.canSuspend = isMultiProcess
    self.externalChanges = externalChanges
    self.activeFlags = .allocate(capacity: 1)
    self.activeFlags.initialize(to: 0)
    self.externalChanges?.attach(to: self)
  }

  deinit {
    self.activeFlags.deallocate()
  }

  @inline(__always)
  private func publishFlags(_ registrations: Registrations) {
    mmkv_atomic_store(self.activeFlags, registrations.activeFlags)
  }

  /// Lock-free check for whether any listener is currently registered.
  @inline(__always)
  var hasListenersFast: Bool {
    mmkv_atomic_load(self.activeFlags) & Self.hasListenersBit != 0
  }

  var hasListeners: Bool {
    self.registrations.withLock { !$0.listeners.isEmpty }
  }

  func subscribe(_ listener: @escaping Listener) -> MMKVSubscription {
    let (identifier, becameActive) = self.registrations.withLock { registrations -> (UInt64, Bool) in
      let wasEmpty = registrations.listeners.isEmpty
      defer { registrations.nextIdentifier &+= 1 }
      registrations.listeners[registrations.nextIdentifier] = listener
      self.publishFlags(registrations)
      return (registrations.nextIdentifier, wasEmpty)
    }
    if becameActive {
      self.externalChanges?.listenersChanged()
    }
    return MMKVSubscription { [weak self] in
      guard let self else { return }
      let becameEmpty = self.registrations.withLock { registrations -> Bool in
        _ = registrations.listeners.removeValue(forKey: identifier)
        self.publishFlags(registrations)
        return registrations.listeners.isEmpty
      }
      if becameEmpty {
        self.externalChanges?.listenersChanged()
      }
    }
  }

  /// Tells listeners that an operation changed `key`, or holds that back while changes are
  /// being deferred. A key that is changed more than once in that time is reported once.
  func notify(key: String) {
    self.notify(.localKeys([key]))
  }

  /// Tells listeners that one operation changed `keys`, together, or holds that back while
  /// changes are being deferred.
  func notify(keys: [String]) {
    guard !keys.isEmpty else { return }
    var seen = Set<String>()
    self.notify(.localKeys(keys.filter { seen.insert($0).inserted }))
  }

  /// Tells listeners that any key may read differently, for `reason`, or holds that back
  /// while changes are being deferred.
  func notifyWholeStore(_ reason: MMKVStore.ChangeBatch.WholeStoreReason) {
    self.notify(.wholeStore(reason))
  }

  /// Tells listeners about what was held back, if nothing is being deferred, and then about
  /// `kind`. While changes are being deferred, `kind` is held back with the rest.
  private func notify(_ kind: MMKVStore.ChangeBatch.Kind, postExternal: Bool = true) {
    let isLocalWrite = postExternal && kind.isLocalFileWrite
    let (delivery, shouldPost): (Delivery, Bool) = self.registrations.withLock { registrations in
      let shouldPost = registrations.recordExternalPost(if: isLocalWrite)
      guard registrations.deferralDepth == 0 else {
        registrations.pending.add(kind)
        self.publishFlags(registrations)
        return (.nothing, false)
      }
      guard !registrations.listeners.isEmpty else {
        registrations.pending = ChangeQueue()
        self.publishFlags(registrations)
        return (.nothing, shouldPost)
      }
      let result: Delivery = .batches(
        registrations.pending.removeAll(),
        then: kind,
        registrations.listenerList
      )
      self.publishFlags(registrations)
      return (result, shouldPost)
    }
    if shouldPost {
      self.externalChanges?.postLocalChange()
    }
    delivery.deliver()
  }

  /// Notes that this process wrote to the store's files, so other processes are notified once
  /// any exclusive lock is released, even when this store has no local listeners.
  func markLocalFileWrite() {
    guard self.externalChanges?.postsNotifications == true else { return }
    if mmkv_atomic_load(self.activeFlags) & (Self.isDeferredBit | Self.hasPendingExternalPostBit)
      == 0
    {
      self.externalChanges?.postLocalChange()
      return
    }
    let shouldPost = self.registrations.withLock { registrations -> Bool in
      let post = registrations.recordExternalPost(if: true)
      self.publishFlags(registrations)
      return post
    }
    if shouldPost {
      self.externalChanges?.postLocalChange()
    }
  }

  /// Discards any pending external changes queued before a `.resumed` whole-store notification.
  func discardPendingExternalChanges() {
    self.registrations.withLock { registrations in
      guard registrations.deferralDepth == 0 else { return }
      registrations.pending = ChangeQueue()
      self.publishFlags(registrations)
    }
  }

  /// Tells listeners that the store is closed, for the last time, and forgets them along with
  /// anything that was being held back for them. Called once the store is closed.
  func finishListeners() {
    let listeners = self.registrations.withLock { registrations in
      defer {
        registrations.listeners = [:]
        registrations.pending = ChangeQueue()
        registrations.hasPendingExternalPost = false
        self.publishFlags(registrations)
      }
      return registrations.listenerList
    }
    for listener in listeners {
      listener(.wholeStore(.closed))
    }
  }

  /// Records that the engine saw another process change the store's file, as `change`: the
  /// keys if it could tell which, and otherwise a change to any key. Called with the engine's
  /// locks held, so listeners are told later, by ``deliverChanges(afterWritingTo:)``.
  func markExternalChange(_ change: MMKVStore.ChangeBatch.Kind) {
    guard self.hasListenersFast else { return }
    self.registrations.withLock { registrations in
      guard !registrations.listeners.isEmpty else { return }
      registrations.pending.add(change)
      self.publishFlags(registrations)
    }
  }

  /// Holds changes back until a matching ``endDeferringChanges()``.
  func beginDeferringChanges() {
    self.registrations.withLock { registrations in
      registrations.deferralDepth += 1
      self.publishFlags(registrations)
    }
  }

  func endDeferringChanges() {
    self.registrations.withLock { registrations in
      registrations.deferralDepth -= 1
      self.publishFlags(registrations)
    }
  }

  /// Tells listeners about the changes that were held back and about the external changes the
  /// engine noticed during an earlier operation, and then about a write to `key` if one was
  /// made. While changes are being deferred, the write is held back with the rest.
  ///
  /// When no listeners are registered, nothing is deferred, and nothing is pending, this returns
  /// after one atomic load without taking the registrations lock.
  @inline(__always)
  func deliverChanges(afterWritingTo key: String? = nil) {
    if mmkv_atomic_load(self.activeFlags) == 0 {
      if key != nil, let coordinator = self.externalChanges {
        coordinator.postLocalChange()
      }
      return
    }
    self.deliverChangesSlow(afterWritingTo: key)
  }

  @inline(never)
  private func deliverChangesSlow(afterWritingTo key: String?) {
    let (delivery, shouldPost): (Delivery, Bool) = self.registrations.withLock { registrations in
      let shouldPost = registrations.recordExternalPost(if: key != nil)
      guard registrations.deferralDepth == 0 else {
        if let key { registrations.pending.add(.localKeys([key])) }
        self.publishFlags(registrations)
        return (.nothing, false)
      }
      guard !registrations.pending.isEmpty else {
        self.publishFlags(registrations)
        guard let key, !registrations.listeners.isEmpty else { return (.nothing, shouldPost) }
        return (.batches([], then: .localKeys([key]), registrations.listenerList), shouldPost)
      }
      let result: Delivery = .batches(
        registrations.pending.removeAll(),
        then: nil,
        registrations.listenerList
      )
      self.publishFlags(registrations)
      return (result, shouldPost)
    }
    if shouldPost {
      self.externalChanges?.postLocalChange()
    }
    delivery.deliver()
    // After what was held back, the write is an operation of its own, and the listeners may
    // have changed while they were told about the rest.
    if case .batches(_, then: nil, _) = delivery, let key {
      self.notify(.localKeys([key]), postExternal: false)
    }
  }

  /// What to tell listeners, found with the registrations locked and told once they are not.
  private enum Delivery {
    case nothing
    /// `kinds` and then `last`, each to every one of `listeners`.
    case batches([MMKVStore.ChangeBatch.Kind], then: MMKVStore.ChangeBatch.Kind?, [Listener])

    func deliver() {
      guard case .batches(let kinds, let last, let listeners) = self else { return }
      for kind in kinds {
        for listener in listeners {
          listener(kind)
        }
      }
      guard let last else { return }
      for listener in listeners {
        listener(last)
      }
    }
  }
}

extension MMKVStoreState {
  private static let all = Lock([UInt: MMKVStoreState]())

  /// Returns the state shared by every store over `engine`.
  ///
  /// The first open of an instance decides its mode and external-change watching, as it does in
  /// the core.
  static func shared(
    for engine: any MMKVEngine,
    id: MMKVStore.ID,
    isMultiProcess: Bool,
    externalChanges: MMKVConfiguration.ExternalChanges
  ) -> MMKVStoreState {
    let instance = engine.instance
    return Self.all.withLock { states in
      if let state = states[instance] {
        return state
      }
      let coordinator =
        isMultiProcess
        ? StoreExternalChangeCoordinator(engine: engine, configuration: externalChanges)
        : nil
      let state = MMKVStoreState(
        id: id,
        isMultiProcess: isMultiProcess,
        externalChanges: coordinator
      )
      if let handle = engine as? EngineHandle, case .swift(let swiftEngine) = handle {
        swiftEngine.attachExternalChangeState(state)
      } else if let swiftEngine = engine as? SwiftEngine {
        swiftEngine.attachExternalChangeState(state)
      }
      states[instance] = state
      return state
    }
  }

  /// Forgets the state of the engine instance `instance`, which is about to be closed. A later
  /// instance may be given the same address.
  static func remove(for instance: UInt) {
    Self.all.withLock { _ = $0.removeValue(forKey: instance) }
  }

  /// The state of the engine instance `instance`, if a store has been made over it.
  static func existing(for instance: UInt) -> MMKVStoreState? {
    Self.all.withLock { $0[instance] }
  }

  /// Records an external change to the engine instance `instance`.
  static func markExternalChange(instance: UInt, _ change: MMKVStore.ChangeBatch.Kind) {
    let state = Self.all.withLock { $0[instance] }
    state?.markExternalChange(change)
  }

  /// Records an external change to every instance of a store with the identifier `id`. The C++
  /// core reports a change by identifier alone, so stores with the same identifier in different
  /// directories are over-notified, which only costs a spurious external change.
  static func markExternalChange(id: String) {
    let states = Self.all.withLock { states in
      states.values.filter { $0.id.rawValue == id }
    }
    for state in states {
      state.markExternalChange(.wholeStore(.externalChange))
    }
  }
}
