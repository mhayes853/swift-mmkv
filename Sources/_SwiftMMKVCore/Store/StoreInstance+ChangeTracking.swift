// Telling which keys another process changed. The C++ core has no counterpart: it reports that a
// store changed, and not what changed.
//
// When another process appends to the file, the records it appended are exactly the keys it set
// or removed, and they are read straight from the file. When it rewrites the whole file, as a
// compaction does, the records this instance knew are gone, so it compares the value of each key
// with the one it last saw. For that it keeps a fingerprint of every value, which it updates as it
// appends records of its own. The fingerprints are only kept once something listens to a
// multi-process store, since nothing else asks what changed, and until the instance lets go of
// its memory.
//
// Nothing here is written to the files, so any process may change the store, whichever core it
// runs.

/// What another process, or another copy of MMKV, changed in a store, as an operation noticed it.
package enum ContentChange: Equatable, Sendable {
  /// The keys that may read differently, each once, in the order they were found.
  case keys([String])
  /// Any key may read differently.
  case unknown

  /// This change and `other` together: the keys of both, or any key if either is unknown.
  mutating func merge(_ other: ContentChange) {
    switch (self, other) {
    case (.keys(let keys), .keys(let others)):
      var seen = Set(keys)
      self = .keys(keys + others.filter { seen.insert($0).inserted })
    default:
      self = .unknown
    }
  }
}

/// A fingerprint of each key's value, as this instance last saw the file.
///
/// Keys are kept in a single arena behind a ``SlotTable``, so updating an existing key's
/// fingerprint or comparing keys across a rewrite decodes no `String` and makes no allocation.
///
/// A value is fingerprinted as it is stored: the bytes of its record's value, decrypted, with
/// the length of a string or byte value and any expiry time. The key is not part of it.
struct ChangeTracker: ~Copyable {
  struct Slot: HashTableSlot {
    var hash: UInt32
    var arenaOffset: UInt32
    var keySize: UInt16
    var fingerprint: UInt64

    static var empty: Slot {
      Slot(hash: 0, arenaOffset: 0, keySize: 0, fingerprint: 0)
    }
  }

  private var table: SlotTable<Slot>
  private var arena: UnsafeMutableRawPointer?
  private var arenaCapacity = 0
  private(set) var arenaUsed = 0
  private var arenaGarbage = 0

  /// The longest value that is its own fingerprint.
  static let maxInlineCount = 7

  private static let hashSeed = UInt64.random(in: .min ... .max)

  init(minimumCapacity: Int = 0, arenaCapacity: Int = 0) {
    self.table = SlotTable<Slot>(minimumCapacity: minimumCapacity)
    if arenaCapacity > 0 {
      self.resizeArena(to: max(arenaCapacity, 256))
    }
  }

  deinit {
    free(self.arena)
  }

  var count: Int {
    self.table.count
  }

  /// The fingerprint of a value whose stored bytes are `value`.
  ///
  /// A value of up to ``maxInlineCount`` bytes, as most numbers, booleans and short strings are,
  /// is its own fingerprint: its bytes, with its length in the top byte. So two such values have
  /// the same fingerprint exactly when they are the same. A longer value's fingerprint is a hash
  /// of its bytes whose top byte is at least 8, so it never collides with an inline value.
  @inline(__always)
  static func fingerprint(_ value: UnsafeRawBufferPointer) -> UInt64 {
    let count = value.count
    if count <= Self.maxInlineCount {
      var bytes: UInt64 = 0
      if let base = value.baseAddress, count > 0 {
        withUnsafeMutableBytes(of: &bytes) {
          $0.baseAddress!.copyMemory(from: base, byteCount: count)
        }
      }
      return UInt64(count) << 56 | UInt64(littleEndian: bytes)
    }
    let base = value.baseAddress!
    var hash = Self.hashSeed ^ (UInt64(count) &* 0x9E37_79B9_7F4A_7C15)
    if count <= 16 {
      let a = base.loadUnaligned(as: UInt64.self)
      let b = base.loadUnaligned(fromByteOffset: count - 8, as: UInt64.self)
      hash = Self.mix(hash ^ a, 0xA076_1D64_78BD_642F ^ b)
      hash = Self.mix(hash, 0x8EBC_6AF0_9C88_C6E3)
    } else {
      var index = 0
      while count - index >= 8 {
        let word = base.loadUnaligned(fromByteOffset: index, as: UInt64.self)
        hash = Self.mix(hash ^ word, 0xA076_1D64_78BD_642F)
        index += 8
      }
      let tail = base.loadUnaligned(fromByteOffset: count - 8, as: UInt64.self)
      hash = Self.mix(hash ^ tail, 0xE703_7ED1_A0B4_28DB)
      hash = Self.mix(hash, 0x8EBC_6AF0_9C88_C6E3)
    }
    // Reserve top-byte values 0..7 exclusively for inline fingerprints.
    if (hash >> 56) <= UInt64(Self.maxInlineCount) {
      hash |= 0x0800_0000_0000_0000
    }
    return hash
  }

  @inline(__always)
  private static func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let product = a.multipliedFullWidth(by: b)
    return product.high ^ product.low
  }

  @inline(__always)
  private func probe(_ key: UnsafeRawBufferPointer, hash: UInt32) -> HashProbe {
    let arena = self.arena
    let count = key.count
    return self.table.probe(hash: hash) { slot in
      guard Int(slot.keySize) == count else { return false }
      guard count > 0 else { return true }
      return rawBytesEqual(arena! + Int(slot.arenaOffset), key.baseAddress!, count: count)
    }
  }

  @inline(__always)
  func fingerprint(of key: UnsafeRawBufferPointer) -> UInt64? {
    guard self.table.count > 0 else { return nil }
    let hash = self.table.hash(key)
    if case .found(let index) = self.probe(key, hash: hash) {
      return self.table[index].fingerprint
    }
    return nil
  }

  @inline(__always)
  func contains(_ key: UnsafeRawBufferPointer) -> Bool {
    self.fingerprint(of: key) != nil
  }

  func forEachKey(_ body: (UnsafeRawBufferPointer) -> Void) {
    let arena = self.arena
    self.table.forEachSlot { _, slot in
      let bytes = UnsafeRawBufferPointer(
        start: arena.map { $0 + Int(slot.arenaOffset) },
        count: Int(slot.keySize)
      )
      body(bytes)
    }
  }

  /// Records that `key` now has `fingerprint`.
  mutating func set(_ fingerprint: UInt64, for key: UnsafeRawBufferPointer) {
    let hash = self.table.hash(key)
    switch self.probe(key, hash: hash) {
    case .found(let index):
      self.table[index].fingerprint = fingerprint
    case .vacant(let index):
      let offset = self.appendKey(key)
      self.table.insert(
        Slot(
          hash: hash,
          arenaOffset: UInt32(truncatingIfNeeded: offset),
          keySize: UInt16(truncatingIfNeeded: key.count),
          fingerprint: fingerprint
        ),
        at: index
      )
    }
  }

  /// Records that `key` now has `value`, or no value when `value` is empty.
  mutating func record(_ key: UnsafeRawBufferPointer, value: UnsafeRawBufferPointer) {
    if value.isEmpty {
      guard self.table.count > 0 else { return }
      let hash = self.table.hash(key)
      if case .found(let index) = self.probe(key, hash: hash) {
        self.arenaGarbage += Int(self.table[index].keySize)
        self.table.remove(at: index)
        self.compactIfNeeded()
      }
      return
    }
    self.set(Self.fingerprint(value), for: key)
  }

  private mutating func appendKey(_ key: UnsafeRawBufferPointer) -> Int {
    let size = key.count
    if self.arenaUsed + size > self.arenaCapacity {
      var capacity = max(self.arenaCapacity, 256)
      while capacity < self.arenaUsed + size {
        capacity *= 2
      }
      self.resizeArena(to: capacity)
    }
    let start = self.arenaUsed
    if let source = key.baseAddress, size > 0 {
      (self.arena! + start).copyMemory(from: source, byteCount: size)
    }
    self.arenaUsed += size
    return start
  }

  private mutating func resizeArena(to capacity: Int) {
    guard let arena = realloc(self.arena, capacity) else {
      fatalError("cannot allocate \(capacity) bytes for change tracker")
    }
    self.arena = arena
    self.arenaCapacity = capacity
  }

  private mutating func compactIfNeeded() {
    guard self.arenaGarbage > 4096, self.arenaGarbage * 2 > self.arenaUsed, let arena = self.arena
    else { return }
    var used = 0
    for index in self.table.slotIndices(orderedBy: { $0.arenaOffset }) {
      var slot = self.table[index]
      let size = Int(slot.keySize)
      if Int(slot.arenaOffset) != used {
        memmove(arena + used, arena + Int(slot.arenaOffset), size)
        slot.arenaOffset = UInt32(used)
        self.table[index] = slot
      }
      used += size
    }
    self.arenaUsed = used
    self.arenaGarbage = 0
    if self.arenaCapacity > 4 * max(used, 256) {
      self.resizeArena(to: max(used * 2, 256))
    }
  }
}

extension StoreState {
  // MARK: - Building

  /// Builds the fingerprints, unless they are already built, nothing loaded, or another process
  /// changed the file since this instance last read it. Called at the end of each operation.
  ///
  /// The fingerprints are built from the index, whose keys and values are read from the file,
  /// so this takes the shared file lock and checks that the metadata still describes what this
  /// instance loaded. If it does not, the fingerprints are built at the end of the operation
  /// that loads the change, which reports it as a change to any key.
  mutating func buildChangeTrackerIfNeeded() {
    guard self.tracksChangedKeys, self.changeTracker == nil, !self.needLoadFromFile,
      self.isFileValid, self.metaFile.isFileValid
    else {
      return
    }
    self.lockProcess(.shared)
    defer { self.unlockProcess(.shared) }
    guard MetaInfo.Summary(reading: self.metaFile.memory!).describes(self.metaInfo) else { return }
    var tracker = ChangeTracker(
      minimumCapacity: self.indexCount,
      arenaCapacity: self.indexCount * 16
    )
    self.forEachFingerprint { key, fingerprint in
      tracker.set(fingerprint, for: key)
    }
    self.changeTracker = consume tracker
  }

  /// Calls `body` with each key's raw bytes, in the order of their records, and the fingerprint
  /// of its value.
  private func forEachFingerprint(_ body: (UnsafeRawBufferPointer, UInt64) -> Void) {
    if self.crypter != nil {
      for slot in self.dicCrypt.slotsInRecordOrder() {
        let fingerprint = self.value(of: self.dicCrypt.entry(at: slot))
          .withBytes(ChangeTracker.fingerprint)
        body(self.dicCrypt.key(at: slot), fingerprint)
      }
    } else if let base = self.dataBase {
      for slot in self.dic.slotsInRecordOrder() {
        let location = self.dic.location(at: slot)
        body(
          RecordIndex.key(at: location, in: base),
          ChangeTracker.fingerprint(RecordIndex.value(at: location, in: base))
        )
      }
    }
  }

  // MARK: - This instance's writes

  /// Records the record this instance just appended for `key`, whose value is `value`, empty for
  /// a removal. Called with the exclusive file lock held, before the record is encrypted.
  @inline(__always)
  mutating func trackAppend(key: UnsafeRawBufferPointer, value: UnsafeRawBufferPointer) {
    self.changeTracker?.record(key, value: value)
  }

  // MARK: - Other processes' writes

  /// The keys another process appended from `position` up to the data's end, which a partial
  /// load just read, with the fingerprints updated to their values: any key if the
  /// fingerprints are not kept.
  mutating func trackAppendedRecords(from position: Int) -> ContentChange {
    guard self.changeTracker != nil, let keys = self.appendedKeys(from: position) else {
      self.changeTracker = nil
      return .unknown
    }
    for key in keys {
      withKeyBytes(key) { bytes in
        self.getRawDataForKey(bytes).withBytes { self.changeTracker!.record(bytes, value: $0) }
      }
    }
    return .keys(keys)
  }

  /// The keys of the records from `position` to the data's end, each once, in the order of
  /// their first record. `nil` if the records cannot be read.
  private func appendedKeys(from position: Int) -> [String]? {
    guard let memory = self.file.memory else { return nil }
    let data = UnsafeRawBufferPointer(start: memory + fixed32Size, count: self.actualSize)
    var keys = [String]()
    var seen: Set<String>?
    func collect(_ key: UnsafeRawBufferPointer) {
      let key = String(decoding: key, as: UTF8.self)
      if keys.isEmpty {
        keys.append(key)
      } else if seen == nil {
        if key != keys[0] {
          var set = Set<String>(minimumCapacity: 4)
          set.insert(keys[0])
          set.insert(key)
          seen = set
          keys.append(key)
        }
      } else if seen!.insert(key).inserted {
        keys.append(key)
      }
    }
    let didRead: Bool
    if let crypter = self.crypter {
      let decrypter = crypter.cloned(at: crypter.state(atOffset: position, in: data))
      var reader = DecryptingReader(ciphertext: data, position: position, decrypter: decrypter)
      didRead = Self.forEachCryptKey(&reader, collect)
    } else {
      didRead = RecordDecoding.forEachKey(data, from: position, collect)
    }
    return didRead ? keys : nil
  }

  /// The keys another process changed by rewriting the whole file, which a full load just read:
  /// those whose values differ from the ones `old` fingerprints, or any key without `old`. The
  /// fingerprints are replaced with the new values'.
  ///
  /// The keys that now have a value come first, in the order of their records, and then the
  /// keys that no longer have one, sorted.
  mutating func trackRewrite(from old: consuming ChangeTracker?) -> ContentChange {
    guard let old else { return .unknown }
    var next = ChangeTracker(
      minimumCapacity: self.indexCount,
      arenaCapacity: max(old.arenaUsed, self.indexCount * 16)
    )
    var keys = [String]()
    var keptCount = 0
    self.forEachFingerprint { key, fingerprint in
      next.set(fingerprint, for: key)
      switch old.fingerprint(of: key) {
      case fingerprint?: keptCount += 1
      case nil: keys.append(String(decoding: key, as: UTF8.self))
      default:
        keptCount += 1
        keys.append(String(decoding: key, as: UTF8.self))
      }
    }
    if keptCount < old.count {
      var removed = [String]()
      old.forEachKey { key in
        if !next.contains(key) {
          removed.append(String(decoding: key, as: UTF8.self))
        }
      }
      removed.sort()
      keys.append(contentsOf: removed)
    }
    self.changeTracker = consume next
    return .keys(keys)
  }
}
