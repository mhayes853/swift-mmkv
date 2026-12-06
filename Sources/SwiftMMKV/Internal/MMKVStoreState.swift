/// The listeners and pending notifications of one underlying MMKV instance.
///
/// An engine hands back the same instance for every open of a directory and identifier, so this
/// is shared by every ``MMKVStore`` over that instance.
final class MMKVStoreState: Sendable {
  /// Called with one batch of changes. Changes that are held back while the store is locked
  /// arrive once it is unlocked.
  typealias Listener = @Sendable (MMKVStore.ChangeBatch.Kind) -> Void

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

    mutating func takeExternalPost(including isLocalWrite: Bool) -> Bool {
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

  private init(
    id: MMKVStore.ID,
    isMultiProcess: Bool,
    externalChanges: StoreExternalChangeCoordinator?
  ) {
    self.id = id
    self.canSuspend = isMultiProcess
    self.externalChanges = externalChanges
    self.externalChanges?.attach(to: self)
  }

  var hasListeners: Bool {
    self.registrations.withLock { !$0.listeners.isEmpty }
  }

  func subscribe(_ listener: @escaping Listener) -> MMKVSubscription {
    let (identifier, becameActive) = self.registrations.withLock { registrations -> (UInt64, Bool) in
      let wasEmpty = registrations.listeners.isEmpty
      defer { registrations.nextIdentifier &+= 1 }
      registrations.listeners[registrations.nextIdentifier] = listener
      return (registrations.nextIdentifier, wasEmpty)
    }
    if becameActive {
      self.externalChanges?.setHasListeners(true)
    }
    return MMKVSubscription { [weak self] in
      guard let self else { return }
      let becameEmpty = self.registrations.withLock { registrations -> Bool in
        _ = registrations.listeners.removeValue(forKey: identifier)
        return registrations.listeners.isEmpty
      }
      if becameEmpty {
        self.externalChanges?.setHasListeners(false)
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
      guard registrations.deferralDepth == 0 else {
        registrations.pending.add(kind)
        if isLocalWrite { registrations.hasPendingExternalPost = true }
        return (.nothing, false)
      }
      let shouldPost = registrations.takeExternalPost(including: isLocalWrite)
      guard !registrations.listeners.isEmpty else {
        registrations.pending = ChangeQueue()
        return (.nothing, shouldPost)
      }
      return (
        .batches(registrations.pending.removeAll(), then: kind, registrations.listenerList),
        shouldPost
      )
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
    let shouldPost = self.registrations.withLock { registrations -> Bool in
      guard registrations.deferralDepth == 0 else {
        registrations.hasPendingExternalPost = true
        return false
      }
      return registrations.takeExternalPost(including: true)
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
  private func markExternalChange(_ change: MMKVStore.ChangeBatch.Kind) {
    self.registrations.withLock { registrations in
      guard !registrations.listeners.isEmpty else { return }
      registrations.pending.add(change)
    }
  }

  /// Holds changes back until a matching ``endDeferringChanges()``.
  func beginDeferringChanges() {
    self.registrations.withLock { $0.deferralDepth += 1 }
  }

  func endDeferringChanges() {
    self.registrations.withLock { $0.deferralDepth -= 1 }
  }

  /// Tells listeners about the changes that were held back and about the external changes the
  /// engine noticed during an earlier operation, and then about a write to `key` if one was
  /// made. While changes are being deferred, the write is held back with the rest.
  ///
  /// When nothing was held back, which is what nearly every write finds, the registrations are
  /// locked only once, and nothing is allocated unless there are listeners to tell.
  func deliverChanges(afterWritingTo key: String? = nil) {
    let (delivery, shouldPost): (Delivery, Bool) = self.registrations.withLock { registrations in
      guard registrations.deferralDepth == 0 else {
        if let key {
          registrations.pending.add(.localKeys([key]))
          registrations.hasPendingExternalPost = true
        }
        return (.nothing, false)
      }
      let shouldPost = registrations.takeExternalPost(including: key != nil)
      guard !registrations.pending.isEmpty else {
        guard let key, !registrations.listeners.isEmpty else { return (.nothing, shouldPost) }
        return (.batches([], then: .localKeys([key]), registrations.listenerList), shouldPost)
      }
      return (
        .batches(registrations.pending.removeAll(), then: nil, registrations.listenerList),
        shouldPost
      )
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
