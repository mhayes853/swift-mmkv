import Foundation
import MHKV
import Testing

/// Keys that Swift's `String` calls equal, because they are canonically equivalent in Unicode,
/// and that MMKV tells apart, because their bytes differ.
///
/// `==` cannot tell what these tests check, so they compare keys as their bytes.
@Suite struct MMKVStoreEquivalentKeyTests {
  /// "é" as one scalar, and as an "e" followed by a combining accent.
  private static let composed = "\u{e9}"
  private static let decomposed = "e\u{301}"

  private var composed: String { Self.composed }
  private var decomposed: String { Self.decomposed }

  private func bytes(_ keys: some Sequence<String>) -> [[UInt8]] {
    keys.map { Array($0.utf8) }
  }

  /// The bytes of the keys of each batch.
  private func batches(_ recorder: ChangeRecorder) -> [[[UInt8]]] {
    recorder.batches.map { batch in
      batch.map { change in
        switch change {
        case .key(let key), .externalKey(let key): Array(key.utf8)
        case .wholeStore: []
        }
      }
    }
  }

  private func makeStoreWithBoth() throws -> MMKVStore {
    let store = try makeStore()
    store.set("composed", forKey: self.composed)
    store.set("decomposed", forKey: self.decomposed)
    return store
  }

  @Test func `Each Key Has A Value Of Its Own`() throws {
    let store = try self.makeStoreWithBoth()

    #expect(store.count == 2)
    #expect(store.value(forKey: self.composed, as: String.self) == "composed")
    #expect(store.value(forKey: self.decomposed, as: String.self) == "decomposed")
    store.removeValue(forKey: self.composed)
    #expect(store.value(forKey: self.decomposed, as: String.self) == "decomposed")
  }

  @Test(arguments: [nil, MMKVConfiguration.Encryption.aes128(key: "secret")])
  func `Listing Keys Finds Each Key`(encryption: MMKVConfiguration.Encryption?) throws {
    let store = try makeStore(encryption: encryption)
    let keys = [composed, decomposed, "\(composed).x", "\(decomposed).x"]
    for key in keys {
      store.set(1.0, forKey: key)
    }

    #expect(store.keys.count == 4)
    #expect(Set(self.bytes(store.keys)) == Set(self.bytes(keys)))
    #expect(store.keys(underKey: "").count == 4)
    #expect(Set(self.bytes(store.keys(underKey: ""))) == Set(self.bytes(keys)))
    let under = store.keys(underKey: self.composed)
    #expect(under.count == 2)
    #expect(Set(self.bytes(under)) == Set(self.bytes([composed, "\(composed).x"])))
  }

  // MARK: - Removal

  @Test func `Removing By A Predicate Asks About And Removes Each Key`() throws {
    let store = try self.makeStoreWithBoth()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    store.removeAll { _ in true }

    #expect(store.count == 0)
    #expect(Set(self.batches(recorder).flatMap { $0 }) == Set(self.bytes([composed, decomposed])))
  }

  @Test func `Removing Under A Prefix Leaves The Keys Under An Equivalent One`() throws {
    let store = try makeStore()
    for key in [composed, decomposed, "\(composed).x", "\(decomposed).x"] {
      store.set(1.0, forKey: key)
    }

    store.removeValues(underKey: self.composed)

    #expect(store.count == 2)
    #expect(store.contains(self.decomposed))
    #expect(store.contains("\(self.decomposed).x"))
  }

  @Test func `Removing Everything Tells Listeners About Each Key`() throws {
    let store = try self.makeStoreWithBoth()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    store.removeAll()

    #expect(self.batches(recorder).count == 1)
    #expect(Set(self.batches(recorder).flatMap { $0 }) == Set(self.bytes([composed, decomposed])))
  }

  // MARK: - Changes

  @Test func `One Operation Names Each Key It Changed, Once`() throws {
    let store = try makeStore()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    store.withExclusiveLock { store in
      store.set(1.0, forKey: self.decomposed)
      store.set(2.0, forKey: self.composed)
      store.set(3.0, forKey: self.decomposed)
    }
    store.removeValues(forKeys: [self.composed, self.decomposed, self.composed])

    #expect(
      self.batches(recorder)
        == [self.bytes([decomposed, composed]), self.bytes([composed, decomposed])]
    )
  }

  @Test func `An Import Tells Listeners About Each Key`() throws {
    let source = try self.makeStoreWithBoth()
    let store = try makeStore()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    #expect(store.importAll(from: source) == 2)

    #expect(self.batches(recorder).count == 1)
    #expect(self.batches(recorder)[0].count == 2)
    #expect(Set(self.batches(recorder)[0]) == Set(self.bytes([composed, decomposed])))
  }

  @Test(.needsFileLocks, arguments: [nil, MMKVConfiguration.Encryption.aes128(key: "secret")])
  func `Reports Each Key Another Process Appended`(
    encryption: MMKVConfiguration.Encryption?
  ) async throws {
    let (other, store) = try makeLinkedStores(mode: .multiProcess, encryption: encryption)
    // The first write to an empty store rewrites its file, and those after it append.
    other.set(1.0, forKey: "a")
    _ = store.count
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }
    var changes = store.changes.makeAsyncIterator()

    other.set(1.0, forKey: self.composed)
    other.set(1.0, forKey: self.decomposed)
    other.set(2.0, forKey: self.composed)
    store.checkForExternalChanges()

    #expect(self.batches(recorder) == [self.bytes([composed, decomposed])])

    // The sequence merges what it is told of while nothing waits for it.
    other.set(1.0, forKey: "a")
    store.checkForExternalChanges()
    let merged = try #require(await changes.next())
    #expect(self.bytes(merged.keys) == self.bytes([composed, decomposed, "a"]))
  }

  @Test(.needsFileLocks) func `Reports Each Key Another Process Removed In A Rewrite`() throws {
    let (other, store) = try makeLinkedStores(mode: .multiProcess)
    other.set(1.0, forKey: self.composed)
    other.set(1.0, forKey: self.decomposed)
    _ = store.count
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    other.removeAll()
    store.checkForExternalChanges()

    #expect(self.batches(recorder).count == 1)
    #expect(Set(self.batches(recorder).flatMap { $0 }) == Set(self.bytes([composed, decomposed])))
  }

  // MARK: - Following a key

  @Test func `A Key Subscription Does Not Hear Of An Equivalent Key`() throws {
    let store = try makeStore()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(forKey: self.composed, recorder.record)
    defer { subscription.cancel() }

    store.set(1.0, forKey: self.decomposed)
    #expect(recorder.batches.isEmpty)

    store.withExclusiveLock { store in
      store.set(1.0, forKey: self.decomposed)
      store.set(1.0, forKey: self.composed)
    }
    #expect(self.batches(recorder) == [self.bytes([composed])])
  }

  @Test func `A Prefix Subscription Does Not Hear Of An Equivalent Prefix`() throws {
    let store = try makeStore()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(underKey: self.composed, recorder.record)
    defer { subscription.cancel() }

    store.set(1.0, forKey: self.decomposed)
    store.set(1.0, forKey: "\(self.decomposed).x")
    store.set(1.0, forKey: self.composed)

    #expect(self.batches(recorder) == [self.bytes([composed])])
  }

  @Test func `A Batch Has No Change Candidate For An Equivalent Key`() throws {
    let store = try makeStore()
    let recorder = ValueRecorder<[Bool]>()
    let subscription = store.subscribe { [composed, decomposed] batch in
      recorder.record([
        batch.hasChangeCandidate(forKey: composed),
        batch.hasChangeCandidate(forKey: decomposed),
        batch.hasChangeCandidates(underKey: composed),
        batch.hasChangeCandidates(underKey: decomposed)
      ])
    }
    defer { subscription.cancel() }

    store.set(1.0, forKey: self.composed)

    #expect(recorder.all == [[true, false, true, false]])
  }

  @Test func `Subscriptions To Several Keys Do Not Hear Of An Equivalent Key`() throws {
    let store = try makeStore()
    let named = ValueRecorder<Int>()
    let typed = ValueRecorder<Int>()
    let subscriptions = [
      store.subscribe(forKeys: [composed, "a"], as: Double.self) { named.record($0.count) },
      store.subscribe(for: MMKVStore.Key<Double>(composed), MMKVStore.Key<Double>("a")) { _, _ in
        typed.record(0)
      }
    ]
    defer { subscriptions.forEach { $0.cancel() } }

    store.set(1.0, forKey: self.decomposed)
    #expect(named.all == [0])
    #expect(typed.all == [0])

    store.set(1.0, forKey: self.composed)
    #expect(named.all == [0, 1])
    #expect(typed.all == [0, 0])
  }

  // MARK: - Typed keys

  @Test func `Typed Keys With Equivalent Names Are Not Equal`() {
    let coder = TextCoder.shared
    let keys = [composed, decomposed, composed]

    #expect(Set(keys.map { MMKVStore.Key<Double>($0) }).count == 2)
    #expect(Set(keys.map { MMKVStore.DefaultedKey<Double>($0, default: 1) }).count == 2)
    #expect(
      Set(keys.map { MMKVStore.CodedKey<Int>($0, encoder: coder, decoder: coder) }).count == 2
    )
    #expect(MMKVStore.Key<Double>(composed) != MMKVStore.Key<Double>(decomposed))
    #expect(MMKVStore.Key<Double>(composed) == MMKVStore.Key<Double>(composed))
  }

  // MARK: - Several values

  /// A dictionary holds one of two equivalent keys. What it holds has to be a pair the store
  /// has, and a key without a value must not take the other's away.
  @Test func `Values Read Together Keep The First Equivalent Key That Has One`() throws {
    let store = try makeStore()
    store.set("composed", forKey: self.composed)
    #expect(store.values(forKeys: [composed, decomposed], as: String.self).count == 1)
    #expect(store.values(forKeys: [decomposed, composed], as: String.self).count == 1)

    store.set("1", forKey: self.composed)
    store.set("2", forKey: self.decomposed)
    for (keys, expected) in [([composed, decomposed], "1"), ([decomposed, composed], "2")] {
      let values = store.values(forKeys: keys, as: String.self)
      #expect(self.bytes(values.keys) == self.bytes([keys[0]]))
      #expect(Array(values.values) == [expected])

      let decoded = ValueRecorder<[[UInt8]: Int]>()
      store.subscribe(forKeys: keys, as: Int.self, with: TextCoder.shared) { results in
        decoded.record(
          Dictionary(
            uniqueKeysWithValues: results.map { (Array($0.key.utf8), $0.value.success ?? -1) }
          )
        )
      }
      .cancel()
      #expect(decoded.all == [[Array(keys[0].utf8): Int(expected)!]])
    }
  }

  // MARK: - Values over several keys

  @Test func `Encoding Into Keys Removes An Equivalent Key It Did Not Write`() throws {
    let store = try makeStore()
    store.set(1.0, forKey: "p.\(self.decomposed)")

    try store.encode([self.composed: 2.0], intoKeysUnder: "p")

    #expect(store.count == 1)
    #expect(store.value(forKey: "p.\(self.composed)", as: Double.self) == 2)
  }

  private struct Parts: Decodable {
    struct Key: CodingKey {
      let stringValue: String
      var intValue: Int? { nil }
      init(stringValue: String) { self.stringValue = stringValue }
      init?(intValue: Int) { nil }
    }

    let values: [[UInt8]: Double]

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: Key.self)
      self.values = try Dictionary(
        uniqueKeysWithValues: container.allKeys.map {
          (Array($0.stringValue.utf8), try container.decode(Double.self, forKey: $0))
        }
      )
    }
  }

  @Test func `Decoding From Keys Finds Each Part`() throws {
    let store = try makeStore()
    store.set(1.0, forKey: "p.\(self.composed)")
    store.set(2.0, forKey: "p.\(self.decomposed)")

    let parts = try store.decode(Parts.self, fromKeysUnder: "p")

    #expect(parts.values == [Array(composed.utf8): 1, Array(decomposed.utf8): 2])
  }

  // MARK: - Description

  @Test func `Describes Each Key`() throws {
    let store = try self.makeStoreWithBoth()

    // Which of the two comes first is not specified.
    let orders = [[composed, decomposed], [decomposed, composed]]
    let descriptions = orders.map { "MMKV (\(store.id)): [\($0.joined(separator: ", "))]" }
    let json = orders.map { "{\"\(store.id)\":[\"\($0.joined(separator: "\",\""))\"]}" }
    #expect(self.bytes(descriptions).contains(Array(store.description.utf8)))
    #expect(self.bytes(json).contains(store.toJSON()))
  }
}
