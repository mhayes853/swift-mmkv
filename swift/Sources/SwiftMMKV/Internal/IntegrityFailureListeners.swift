/// The process-wide listeners for ``MMKVStore/IntegrityFailure``.
enum IntegrityFailureListeners {
  typealias Listener = @Sendable (MMKVStore.IntegrityFailure) -> Void

  private struct Registrations {
    var listeners = [Int: Listener]()
    var nextIdentifier = 0
  }

  private static let registrations = Lock(Registrations())

  static func add(_ listener: @escaping Listener) -> MMKVSubscription {
    let identifier = self.registrations.withLock { registrations in
      defer { registrations.nextIdentifier &+= 1 }
      registrations.listeners[registrations.nextIdentifier] = listener
      return registrations.nextIdentifier
    }
    return MMKVSubscription {
      self.registrations.withLock { _ = $0.listeners.removeValue(forKey: identifier) }
    }
  }

  static func send(id: String, kind: MMKVStore.IntegrityFailure.Kind) {
    let listeners = self.registrations.withLock { Array($0.listeners.values) }
    guard !listeners.isEmpty else { return }
    let failure = MMKVStore.IntegrityFailure(id: MMKVStore.ID(rawValue: id), kind: kind)
    for listener in listeners {
      listener(failure)
    }
  }
}
