/// Coordinates automatic external-change detection (push notifications and metadata polling)
/// and outgoing cross-process write notifications for one open multi-process store instance on
/// the Swift engine.
final class StoreExternalChangeCoordinator: Sendable {
  private struct State: Sendable {
    weak var storeState: MMKVStoreState?
    var hasListeners = false
    var isSuspended = false
    var isPollingPaused = false
    var isClosed = false
    var pollSubscription: MMKVSubscription?
    var notificationSubscription: MMKVSubscription?

    var isActive: Bool {
      self.hasListeners && !self.isSuspended && !self.isClosed
    }

    var shouldPoll: Bool {
      self.isActive && !self.isPollingPaused
    }
  }

  private let engine: any MMKVEngine
  private let pollInterval: Duration?
  private let notifier: CrossProcessNotifier?
  private let state = Lock(State())

  /// Whether this coordinator posts cross-process notifications when local writes occur.
  var postsNotifications: Bool {
    self.notifier != nil
  }

  init?(
    engine: any MMKVEngine,
    configuration: MMKVConfiguration.ExternalChanges
  ) {
    guard let metaFilePath = engine.externalChangeMetaFilePath else { return nil }
    guard configuration.usesNotifications || configuration.pollInterval != nil else { return nil }
    self.engine = engine
    self.pollInterval = configuration.pollInterval
    self.notifier =
      configuration.usesNotifications ? CrossProcessNotifier(metaFilePath: metaFilePath) : nil
  }

  /// Attaches the owning store state before the state is exposed to callers.
  func attach(to storeState: MMKVStoreState) {
    self.state.withLock { $0.storeState = storeState }
  }

  /// Notifies other processes that this store's files changed.
  func postLocalChange() {
    self.notifier?.post()
  }

  /// Flushes any coalesced cross-process notification immediately.
  func flushPendingPost() {
    self.notifier?.flush()
  }

  /// Reconciles active watches with the store's current listener presence.
  func listenersChanged() {
    self.update { state in
      state.hasListeners = state.storeState?.hasListeners ?? false
    }
  }

  func setSuspended(_ isSuspended: Bool) {
    self.update { $0.isSuspended = isSuspended }
  }

  func setPollingPaused(_ isPaused: Bool) {
    self.update { $0.isPollingPaused = isPaused }
  }

  /// Stops all watching and flushes any pending write notification before the store closes.
  func close() {
    self.update { $0.isClosed = true }
    self.notifier?.flush(closing: true)
  }

  /// Checks mapped metadata and reloads within one store-lock transaction if it changed, then
  /// delivers any noticed changes to listeners.
  func checkIfChanged(blocking: Bool) {
    guard let storeState = self.state.withLock({ $0.storeState }),
      let pass = storeState.gate.enter()
    else {
      return
    }
    let didCheck = self.engine.checkContentChangedIfNeeded(blocking: blocking)
    storeState.gate.leave(pass)
    if didCheck {
      storeState.deliverChanges()
    }
  }

  private func update(_ mutate: (inout State) -> Void) {
    self.state.withLock { mutate(&$0) }
    if let interval = self.pollInterval {
      self.reconcile(\.pollSubscription, shouldRun: \.shouldPoll) {
        ExternalChangePoller.shared.add(interval: interval) { [weak self] in
          self?.checkIfChanged(blocking: false)
        }
      }
    }
    if let notifier = self.notifier {
      self.reconcile(\.notificationSubscription, shouldRun: \.isActive) {
        notifier.subscribe { [weak self] in
          self?.checkIfChanged(blocking: true)
        }
      }
    }
  }

  /// Starts or cancels the subscription at `slot` so its presence matches `shouldRun`, running
  /// side effects outside the lock.
  private func reconcile(
    _ slot: WritableKeyPath<State, MMKVSubscription?>,
    shouldRun: KeyPath<State, Bool>,
    start: () -> MMKVSubscription?
  ) {
    enum Action { case none, start, stop(MMKVSubscription) }
    let action: Action = self.state.withLock { state in
      if state[keyPath: shouldRun] {
        return state[keyPath: slot] == nil ? .start : .none
      }
      guard let existing = state[keyPath: slot] else { return .none }
      state[keyPath: slot] = nil
      return .stop(existing)
    }
    switch action {
    case .none:
      break
    case .stop(let existing):
      existing.cancel()
    case .start:
      guard let subscription = start() else { return }
      let keep = self.state.withLock { state -> Bool in
        guard state[keyPath: shouldRun], state[keyPath: slot] == nil else { return false }
        state[keyPath: slot] = subscription
        return true
      }
      if !keep {
        subscription.cancel()
      }
    }
  }
}
