/// Changes waiting to be delivered, merged so that at most one batch of each kind waits.
///
/// Waiting local keys become one ``MMKVStore/ChangeBatch/Kind/localKeys(_:)`` batch, and
/// waiting external keys one ``MMKVStore/ChangeBatch/Kind/externalKeys(_:)`` batch, each with
/// its keys once, in the order they first changed. A whole-store change waits once for each
/// reason, and makes the external keys that wait with it redundant, since it already says any
/// key may have changed. Local keys are never dropped, so a listener always learns of each key
/// this process wrote. So however much is waiting, it holds each key of the store at most
/// twice.
///
/// The batches keep the order in which the first of each was added.
struct ChangeQueue: Sendable {
  typealias Kind = MMKVStore.ChangeBatch.Kind

  /// The waiting batches, in order. The keys of the two that name keys are kept apart, so that
  /// adding to them appends in place.
  private var batches = [Batch]()
  private var localKeys = Keys()
  private var externalKeys = Keys()

  private enum Batch: Equatable {
    case localKeys
    case externalKeys
    case wholeStore(MMKVStore.ChangeBatch.WholeStoreReason)
  }

  /// The keys of a waiting batch, each once, in the order they first changed.
  private struct Keys {
    var list = [String]()
    var seen = Set<String>()

    /// Adds the keys that are not here yet, and says whether these are the first.
    mutating func add(_ keys: [String]) -> Bool {
      let wasEmpty = self.list.isEmpty
      for key in keys where self.seen.insert(key).inserted {
        self.list.append(key)
      }
      return wasEmpty && !self.list.isEmpty
    }
  }

  var isEmpty: Bool {
    self.batches.isEmpty
  }

  mutating func add(_ kind: Kind) {
    switch kind {
    case .localKeys(let keys):
      if self.localKeys.add(keys) {
        self.batches.append(.localKeys)
      }
    case .externalKeys(let keys):
      let hasWholeStore = self.batches.contains { batch in
        if case .wholeStore = batch { true } else { false }
      }
      if !hasWholeStore, self.externalKeys.add(keys) {
        self.batches.append(.externalKeys)
      }
    case .wholeStore(let reason):
      guard !self.batches.contains(.wholeStore(reason)) else { return }
      self.batches.removeAll { $0 == .externalKeys }
      self.externalKeys = Keys()
      self.batches.append(.wholeStore(reason))
    }
  }

  /// Removes and returns the batch that has waited longest.
  mutating func removeFirst() -> Kind? {
    guard !self.batches.isEmpty else { return nil }
    let batch = self.batches.removeFirst()
    defer {
      switch batch {
      case .localKeys: self.localKeys = Keys()
      case .externalKeys: self.externalKeys = Keys()
      case .wholeStore: break
      }
    }
    return self.kind(of: batch)
  }

  /// Removes and returns every waiting batch.
  mutating func removeAll() -> [Kind] {
    guard !self.batches.isEmpty else { return [] }
    defer { self = ChangeQueue() }
    return self.batches.map(self.kind(of:))
  }

  private func kind(of batch: Batch) -> Kind {
    switch batch {
    case .localKeys: .localKeys(self.localKeys.list)
    case .externalKeys: .externalKeys(self.externalKeys.list)
    case .wholeStore(let reason): .wholeStore(reason)
    }
  }
}
