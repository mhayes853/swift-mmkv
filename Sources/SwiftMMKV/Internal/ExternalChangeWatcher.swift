/// Coordinates automatic external-change detection (push notifications and metadata polling)
/// for one open multi-process store instance on the Swift engine.
final class ExternalChangeWatcher: Sendable {
  private struct State: Sendable {
    weak var storeState: MMKVStoreState?
    var hasListeners = false
    var isSuspended = false
    var isClosed = false
    var pollingPauseTokens = Set<ObjectIdentifier>()
    var pollerID: UInt64?
    var notificationSubscription: CrossProcessNotifier.Subscription?

    var shouldPoll: Bool {
      self.hasListeners && !self.isSuspended && !self.isClosed && self.pollingPauseTokens.isEmpty
    }

    var shouldListenForNotifications: Bool {
      self.hasListeners && !self.isSuspended && !self.isClosed
    }
  }

  private let engine: any MMKVEngine
  private let notificationName: String?
  private let pollInterval: Duration?
  private let publisher: CrossProcessNotifier.Publisher?
  private let state = Lock(State())

  /// Whether this watcher posts cross-process notifications when local writes occur.
  var postsNotifications: Bool {
    self.publisher != nil
  }

  /// Whether this watcher has any automatic observation configured (push or polling).
  var isAutomatic: Bool {
    self.notificationName != nil || self.pollInterval != nil
  }

  init?(
    engine: any MMKVEngine,
    configuration: MMKVConfiguration.ExternalChanges
  ) {
    guard let notificationName = engine.externalChangeNotificationName else { return nil }
    let usesNotifications = configuration.usesNotifications
    let pollInterval = configuration.pollInterval
    guard usesNotifications || pollInterval != nil else { return nil }
    self.engine = engine
    self.notificationName = usesNotifications ? notificationName : nil
    self.pollInterval = pollInterval
    self.publisher = usesNotifications ? CrossProcessNotifier.Publisher(name: notificationName) : nil
  }

  /// Attaches the owning store state before the state is exposed to callers.
  func attach(to storeState: MMKVStoreState) {
    self.state.withLock { $0.storeState = storeState }
  }

  /// Notifies other processes that this store's files changed.
  func postLocalChange() {
    self.publisher?.post()
  }

  /// Flushes any coalesced cross-process notification immediately.
  func flushPendingPost() {
    self.publisher?.flush()
  }

  func setHasListeners(_ hasListeners: Bool) {
    self.update { $0.hasListeners = hasListeners }
  }

  func setSuspended(_ isSuspended: Bool) {
    self.update { $0.isSuspended = isSuspended }
  }

  func pausePolling(token: ObjectIdentifier) {
    self.update { $0.pollingPauseTokens.insert(token) }
  }

  func resumePolling(token: ObjectIdentifier) {
    self.update { $0.pollingPauseTokens.remove(token) }
  }

  /// Stops all watching and flushes any pending write notification before the store closes.
  func close() {
    let (pollerID, notificationSubscription) = self.state.withLock { state -> (
      UInt64?, CrossProcessNotifier.Subscription?
    ) in
      state.isClosed = true
      defer {
        state.pollerID = nil
        state.notificationSubscription = nil
      }
      return (state.pollerID, state.notificationSubscription)
    }
    if let pollerID {
      ExternalChangePoller.shared.remove(pollerID)
    }
    notificationSubscription?.cancel()
    self.publisher?.close()
  }

  /// Checks whether mapped metadata changed without taking a file lock, and if so runs a full
  /// external-change check through the store's gate and delivers any changes to listeners.
  func checkIfChanged(blocking: Bool) {
    guard let storeState = self.state.withLock({ $0.storeState }) else { return }
    let mayHaveChanged: Bool
    if let pass = storeState.gate.enterPassive() {
      defer { storeState.gate.leave(pass) }
      mayHaveChanged = self.engine.hasExternalChangesHint(blocking: blocking)
    } else {
      return
    }
    guard mayHaveChanged else { return }
    guard let pass = storeState.gate.enter() else { return }
    self.engine.checkContentChanged()
    storeState.gate.leave(pass)
    storeState.deliverChanges()
  }

  private func update(_ mutate: (inout State) -> Void) {
    enum PollAction {
      case none
      case start(Duration)
      case stop(UInt64)
    }
    enum NotifyAction {
      case none
      case start(String)
      case stop(CrossProcessNotifier.Subscription)
    }

    let (pollAction, notifyAction) = self.state.withLock { state -> (PollAction, NotifyAction) in
      mutate(&state)

      let pollAction: PollAction
      if state.shouldPoll, let interval = self.pollInterval {
        pollAction = state.pollerID == nil ? .start(interval) : .none
      } else if let pollerID = state.pollerID {
        state.pollerID = nil
        pollAction = .stop(pollerID)
      } else {
        pollAction = .none
      }

      let notifyAction: NotifyAction
      if state.shouldListenForNotifications, let name = self.notificationName {
        notifyAction = state.notificationSubscription == nil ? .start(name) : .none
      } else if let subscription = state.notificationSubscription {
        state.notificationSubscription = nil
        notifyAction = .stop(subscription)
      } else {
        notifyAction = .none
      }

      return (pollAction, notifyAction)
    }

    switch pollAction {
    case .none:
      break
    case .stop(let pollerID):
      ExternalChangePoller.shared.remove(pollerID)
    case .start(let interval):
      let pollerID = ExternalChangePoller.shared.add(interval: interval) { [weak self] in
        self?.checkIfChanged(blocking: false)
      }
      let shouldRemove = self.state.withLock { state -> Bool in
        guard state.shouldPoll, state.pollerID == nil else { return true }
        state.pollerID = pollerID
        return false
      }
      if shouldRemove {
        ExternalChangePoller.shared.remove(pollerID)
      }
    }

    switch notifyAction {
    case .none:
      break
    case .stop(let subscription):
      subscription.cancel()
    case .start(let name):
      guard
        let subscription = CrossProcessNotifier.subscribe(name: name, { [weak self] in
          self?.checkIfChanged(blocking: true)
        })
      else {
        return
      }
      let shouldCancel = self.state.withLock { state -> Bool in
        guard state.shouldListenForNotifications, state.notificationSubscription == nil else {
          return true
        }
        state.notificationSubscription = subscription
        return false
      }
      if shouldCancel {
        subscription.cancel()
      }
    }
  }
}
