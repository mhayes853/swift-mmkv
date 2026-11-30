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
/// A value is fingerprinted as it is stored: the bytes of its record's value, decrypted, with
/// the length of a string or byte value and any expiry time. The key is not part of it.
struct ChangeTracker {
  var fingerprints: [String: UInt64]

  /// The longest value that is its own fingerprint.
  static let maxInlineCount = 7

  /// The fingerprint of a value whose stored bytes are `value`.
  ///
  /// A value of up to ``maxInlineCount`` bytes, as most numbers, booleans and short strings are,
  /// is its own fingerprint: its bytes, with its length in the top byte. So two such values have
  /// the same fingerprint exactly when they are the same. A longer value's fingerprint is a hash
  /// of its bytes, which matches another value's only by a 1 in 2^64 chance.
  static func fingerprint(_ value: UnsafeRawBufferPointer) -> UInt64 {
    if value.count <= Self.maxInlineCount {
      var bytes: UInt64 = 0
      withUnsafeMutableBytes(of: &bytes) { $0.copyMemory(from: value) }
      return UInt64(value.count) << 56 | UInt64(littleEndian: bytes)
    }
    var hasher = Hasher()
    hasher.combine(bytes: value)
    return UInt64(bitPattern: Int64(hasher.finalize()))
  }

  /// Records that `key` now has `value`, or no value when `value` is empty.
  mutating func record(_ key: String, value: UnsafeRawBufferPointer) {
    if value.isEmpty {
      self.fingerprints.removeValue(forKey: key)
    } else {
      self.fingerprints[key] = Self.fingerprint(value)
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
    var fingerprints = [String: UInt64](minimumCapacity: self.indexCount)
    self.forEachFingerprint { fingerprints[$0] = $1 }
    self.changeTracker = ChangeTracker(fingerprints: fingerprints)
  }

  /// Calls `body` with each key the index holds, in the order of their records, and the
  /// fingerprint of its value.
  private func forEachFingerprint(_ body: (String, UInt64) -> Void) {
    if self.crypter != nil {
      for slot in self.dicCrypt.slotsInRecordOrder() {
        let fingerprint = self.value(of: self.dicCrypt.entry(at: slot))
          .withBytes(ChangeTracker.fingerprint)
        body(String(decoding: self.dicCrypt.key(at: slot), as: UTF8.self), fingerprint)
      }
    } else if let base = self.dataBase {
      for slot in self.dic.slotsInRecordOrder() {
        let location = self.dic.location(at: slot)
        body(
          String(decoding: RecordIndex.key(at: location, in: base), as: UTF8.self),
          ChangeTracker.fingerprint(RecordIndex.value(at: location, in: base))
        )
      }
    }
  }

  // MARK: - This instance's writes

  /// Records the record this instance just appended for `key`, whose value is `value`, empty for
  /// a removal. Called with the exclusive file lock held, before the record is encrypted.
  mutating func trackAppend(key: UnsafeRawBufferPointer, value: UnsafeRawBufferPointer) {
    self.changeTracker?.record(String(decoding: key, as: UTF8.self), value: value)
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
        self.getRawDataForKey(bytes).withBytes { self.changeTracker!.record(key, value: $0) }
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
    var seen = Set<String>()
    func collect(_ key: UnsafeRawBufferPointer) {
      let key = String(decoding: key, as: UTF8.self)
      if seen.insert(key).inserted { keys.append(key) }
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
  mutating func trackRewrite(from old: ChangeTracker?) -> ContentChange {
    guard let old else { return .unknown }
    var fingerprints = [String: UInt64](minimumCapacity: self.indexCount)
    var keys = [String]()
    var keptCount = 0
    self.forEachFingerprint { key, fingerprint in
      fingerprints[key] = fingerprint
      switch old.fingerprints[key] {
      case fingerprint?: keptCount += 1
      case nil: keys.append(key)
      default:
        keptCount += 1
        keys.append(key)
      }
    }
    if keptCount < old.fingerprints.count {
      keys += old.fingerprints.keys.filter { fingerprints[$0] == nil }.sorted()
    }
    self.changeTracker = ChangeTracker(fingerprints: fingerprints)
    return .keys(keys)
  }
}
