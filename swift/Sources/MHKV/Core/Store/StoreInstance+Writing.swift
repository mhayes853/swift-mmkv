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

// Writing records, growing and compacting the file, and keeping the metadata in step, from
// MMKV_IO.cpp.

/// The size of the placeholder at the start of the data, a varint that readers skip.
let itemSizeHolderSize = 4

/// A full rewrite's data: either the records already in the file, to be moved into place, or
/// encoded records (`std::pair<MMBuffer, size_t>` from `prepareEncode`).
struct PreparedData {
  /// Encoded records, without the size the C++ core's container starts with, or `nil` to move
  /// the records already in the file.
  var encoded: [UInt8]?
  /// The size of the rewritten data, including the placeholder.
  var totalSize: Int
  /// An encrypted store's slots in record order, sorted once for both preparing and rewriting,
  /// and the index's version when they were.
  var cryptOrder: (slots: LazyMapSequence<[UInt64], Int>, version: Int)? = nil
}

extension StoreState {
  // MARK: - Reading values

  /// The bytes of `key`'s value, including any expiry time, or no bytes (`getRawDataForKey`).
  func getRawDataForKey(_ key: UnsafeRawBufferPointer) -> RawValue {
    if self.crypter != nil {
      guard let entry = self.dicCrypt.entry(of: key) else { return .empty }
      return self.value(of: entry)
    }
    guard let base = self.dataBase, let location = self.dic.location(of: key, base: base) else {
      return .empty
    }
    return .mapped(RecordIndex.value(at: location, in: base))
  }

  /// The bytes of `key`'s value without its expiry time, after loading any changes
  /// (`getDataForKey`).
  mutating func getDataForKey(_ key: UnsafeRawBufferPointer) -> RawValue {
    self.checkLoadData()
    if self.enableKeyExpire {
      return self.getDataWithoutMTimeForKey(key)
    }
    return self.getRawDataForKey(key)
  }

  // MARK: - Writing values

  /// Writes `data` as `key`'s value (`setDataForKey(data, key, isDataHolder)`). A data holder is a
  /// string or raw bytes, whose length is written before them inside the value.
  mutating func setDataForKey(
    _ data: UnsafeRawBufferPointer,
    _ key: UnsafeRawBufferPointer,
    isDataHolder: Bool
  ) -> Bool {
    if (!isDataHolder && data.isEmpty) || key.isEmpty {
      return false
    }
    guard Self.encodedValueLength(data.count, isDataHolder: isDataHolder) != nil else {
      Log.error("[\(self.id)] reject value too large to encode: \(data.count)")
      return false
    }
    if self.crypter != nil {
      guard self.setCryptDataForKey(data, key, isDataHolder: isDataHolder) else {
        return false
      }
      self.hasFullWriteback = false
      return true
    }
    // One lookup serves the whole write: the slot found is updated afterwards, unless keys were
    // added or removed in between.
    let hash = self.dic.hash(key)
    let probe = self.dic.probe(key, hash: hash, base: self.dataBase)
    let version = self.dic.version
    let location: RecordLocation?
    if case .found(let slot) = probe {
      let existing = self.dic.location(at: slot)
      if self.isCompareBeforeSetEnabled, let base = self.dataBase {
        let old = RecordIndex.value(at: existing, in: base)
        if isDataHolder {
          var input = CodedInput(old)
          if let range = try? input.readLengthDelimited(exactly: true),
            data.elementsEqual(input.bytes(in: range))
          {
            return true
          }
        } else if data.elementsEqual(old) {
          return true
        }
      }
      // The C++ core rewrites a single-process store from the start when this is its only key.
      // That destroys the record the metadata describes before the metadata describes the new
      // one, so a process that stops in between loses the key. Appending leaves the old record
      // in place until the metadata is updated.
      location = self.appendDataWithKey(
        data,
        key: key,
        isDataHolder: isDataHolder,
        checkLimitAfterSpace: !self.enableKeyExpire
      )
    } else {
      location = self.appendDataWithKey(data, key: key, isDataHolder: isDataHolder)
    }
    guard let location else { return false }
    self.setLocation(location, for: key, hash: hash, probe: probe, version: version)
    self.hasFullWriteback = false
    return true
  }

  /// Records `location` as `key`'s, in the slot `probe` found when the index was at `version`.
  private mutating func setLocation(
    _ location: RecordLocation,
    for key: UnsafeRawBufferPointer,
    hash: UInt32,
    probe: RecordIndex.Probe,
    version: Int
  ) {
    guard self.dic.version == version else {
      // Making space removed expired keys, which moves others between slots.
      self.dic.set(location, for: key, base: self.dataBase)
      return
    }
    switch probe {
    case .found(let slot): self.dic.setLocation(location, at: slot)
    case .vacant(let slot): self.dic.insert(location, hash: hash, at: slot)
    }
  }

  /// The length of a value as written, or `nil` if it cannot be represented (`encodedValueLength`).
  static func encodedValueLength(_ dataLength: Int, isDataHolder: Bool) -> Int? {
    guard dataLength <= maximumDataSize else { return nil }
    var length = dataLength
    if isDataHolder {
      length += pbRawVarint32Size(UInt32(dataLength))
    }
    return length <= maximumDataSize ? length : nil
  }

  struct EncodedEntrySize {
    var keyValueSize: Int
    var valueLength: Int
    var totalSize: Int
  }

  /// The size of a record, or `nil` if it cannot be represented (`encodedEntrySize`).
  ///
  /// - Parameter needsPlainHolder: Whether the record must fit the plain-text index, which keeps
  ///   the size of the key and the two length prefixes in 16 bits.
  @inline(__always)
  static func encodedEntrySize(
    keyLength: Int,
    dataLength: Int,
    isDataHolder: Bool,
    needsPlainHolder: Bool
  ) -> EncodedEntrySize? {
    guard keyLength <= keySizeLimit,
      let valueLength = Self.encodedValueLength(dataLength, isDataHolder: isDataHolder)
    else {
      return nil
    }
    let keyPrefix = keyLength < 0x80 ? 1 : pbRawVarint32Size(UInt32(keyLength))
    let valuePrefix = valueLength < 0x80 ? 1 : pbRawVarint32Size(UInt32(valueLength))
    let keyValueSize = keyPrefix + keyLength + valuePrefix
    if needsPlainHolder && keyValueSize > Int(UInt16.max) {
      return nil
    }
    let totalSize = keyValueSize + valueLength
    guard totalSize <= maximumDataSize else { return nil }
    return EncodedEntrySize(
      keyValueSize: keyValueSize,
      valueLength: valueLength,
      totalSize: totalSize
    )
  }

  /// Appends a record for `key` (`appendDataWithKey(data, key)` and `doAppendDataWithKey`).
  ///
  /// - Parameter checkLimitAfterSpace: When overwriting an existing key in a non-expiring
  ///   plain-text store, makes space before checking `itemSizeLimit`, matching the C++ core's
  ///   `appendDataWithKey(data, kvHolder)` without doing space or size checks twice.
  mutating func appendDataWithKey(
    _ data: UnsafeRawBufferPointer,
    key: UnsafeRawBufferPointer,
    isDataHolder: Bool,
    checkLimitAfterSpace: Bool = false
  ) -> RecordLocation? {
    guard
      let entry = Self.encodedEntrySize(
        keyLength: key.count,
        dataLength: data.count,
        isDataHolder: isDataHolder,
        needsPlainHolder: self.crypter == nil
      )
    else {
      Log.error(
        "[\(self.id)] reject unrepresentable key/value lengths, key=\(key.count), value=\(data.count)"
      )
      return nil
    }
    if !checkLimitAfterSpace && !self.checkSizeLimit(entry.totalSize) {
      return nil
    }
    guard self.ensureMemorySize(entry.totalSize), self.isFileValid else { return nil }
    if checkLimitAfterSpace && !self.checkSizeLimit(entry.totalSize) {
      return nil
    }
    guard let outputState = self.output,
      outputState.size - outputState.position >= entry.totalSize,
      let memory = self.file.memory
    else {
      Log.error("\(CodingError.outOfSpace)")
      return nil
    }
    if CryptEntry.isValueStoredAsOffset(entry.valueLength), let state = self.crypter?.state {
      self.appendState = state
    }
    let offset = self.actualSize
    let pointer = memory + fixed32Size + outputState.position
    Self.writeRecordUnchecked(
      to: pointer,
      key: key,
      data: data,
      isDataHolder: isDataHolder,
      valueLength: entry.valueLength
    )
    self.output = OutputState(
      position: outputState.position + entry.totalSize,
      size: outputState.size
    )
    // The value ends the record.
    if self.changeTracker != nil {
      self.trackAppend(
        key: key,
        value: UnsafeRawBufferPointer(
          start: pointer + entry.keyValueSize,
          count: entry.valueLength
        )
      )
    }
    self.crypter?.encrypt(pointer, pointer, count: entry.totalSize)
    let recordStart = fixed32Size + outputState.position
    self.file.didChange(recordStart..<recordStart + entry.totalSize)
    self.actualSize = offset + entry.totalSize
    self.didAppend = true
    self.updateCRCDigest(UnsafeRawBufferPointer(start: pointer, count: entry.totalSize))
    return RecordLocation(
      computedKVSize: UInt16(truncatingIfNeeded: entry.keyValueSize),
      keySize: UInt16(truncatingIfNeeded: key.count),
      valueSize: UInt32(truncatingIfNeeded: entry.valueLength),
      offset: UInt32(truncatingIfNeeded: offset)
    )
  }

  @inline(__always)
  private static func writeRecordUnchecked(
    to dest: UnsafeMutableRawPointer,
    key: UnsafeRawBufferPointer,
    data: UnsafeRawBufferPointer,
    isDataHolder: Bool,
    valueLength: Int
  ) {
    var offset = writeVarintUnchecked(UInt64(UInt32(truncatingIfNeeded: key.count)), to: dest)
    if let keyBase = key.baseAddress, key.count > 0 {
      (dest + offset).copyMemory(from: keyBase, byteCount: key.count)
      offset += key.count
    }
    if isDataHolder {
      offset += writeVarintUnchecked(
        UInt64(UInt32(truncatingIfNeeded: valueLength)),
        to: dest + offset
      )
    }
    offset += writeVarintUnchecked(
      UInt64(UInt32(truncatingIfNeeded: data.count)),
      to: dest + offset
    )
    if let dataBase = data.baseAddress, data.count > 0 {
      (dest + offset).copyMemory(from: dataBase, byteCount: data.count)
    }
  }

  /// Whether a record of `size` is within the item size limit (`checkSizeLimit`).
  func checkSizeLimit(_ size: Int) -> Bool {
    if self.itemSizeLimit != 0 && size > storedSize(self.itemSizeLimit) {
      Log.error(
        "[\(self.id)] itemSizeLimit \(self.itemSizeLimit): ignore value size \(size) too large"
      )
      return false
    }
    return true
  }

  /// Runs `body` with the output over the current mapping, keeping the position it ends at even
  /// if it throws part way, as the C++ core's `m_output` does.
  mutating func withOutput<R>(_ body: (inout CodedOutput) throws(CodingError) -> R)
    throws(CodingError) -> R
  {
    guard let state = self.output, let memory = self.file.memory else { throw .outOfSpace }
    // `body` writes to a copy, which is stored back once it returns or throws.
    var output = CodedOutput(base: memory + fixed32Size, size: state.size, position: state.position)
    defer { self.output = OutputState(position: output.position, size: state.size) }
    return try body(&output)
  }

  // MARK: - Making space

  /// Makes room for `newSize` more bytes, compacting the file, and growing it if that is not
  /// enough (`ensureMemorySize`).
  mutating func ensureMemorySize(_ newSize: Int) -> Bool {
    if self.isMultiProcess, let output = self.output, newSize > 0 {
      // The page holding the end of the data is part of the file however another process has
      // resized it, so only a write that reaches a later page needs the file's size.
      let start = fixed32Size + output.position
      if (start + newSize - 1) / pageSize != (start - 1) / pageSize {
        self.remapIfFileShrunk()
      }
    }
    guard self.checkFileValid(), self.checkWritable(), self.checkDecodable() else { return false }
    if newSize > maximumDataSize {
      return false
    }
    let exceedsActualSize = self.actualSize > maximumDataSize - newSize
    let spaceLeft = self.output?.spaceLeft ?? 0
    if newSize >= spaceLeft || self.indexCount == 0 || exceedsActualSize {
      if self.enableKeyExpire {
        self.filterExpiredKeys()
      }
      let prepared = self.prepareEncode()
      if prepared.totalSize > maximumDataSize - newSize {
        Log.error(
          "[\(self.id)] reject write exceeding maximum actual size, compacted=\(prepared.totalSize), incoming=\(newSize)"
        )
        return false
      }
      // An empty index means this is the first write, so there is nothing to sync.
      return self.expandAndWriteBack(newSize, prepared, needSync: self.indexCount != 0)
    }
    return true
  }

  /// The records to rewrite: those already in the file (`prepareEncode(m_dic)`).
  func prepareEncode() -> PreparedData {
    if self.crypter != nil {
      return self.prepareEncodeCrypt()
    }
    var totalSize = itemSizeHolderSize
    self.dic.forEachRecord { _, location in
      totalSize += location.size
    }
    return PreparedData(encoded: nil, totalSize: totalSize)
  }

  /// The records to rewrite from an encoded list of keys and values (`prepareEncode(MMKVVector)`).
  func prepareEncode(_ records: [(key: StoreKey, value: [UInt8])]) -> PreparedData {
    var containerSize = 0
    for record in records where !record.key.bytes.isEmpty {
      containerSize += pbRawVarint32Size(UInt32(record.key.bytes.count)) + record.key.bytes.count
      containerSize += pbRawVarint32Size(UInt32(record.value.count)) + record.value.count
    }
    var encoded = [UInt8](repeating: 0, count: containerSize)
    encoded.withUnsafeMutableBytes { buffer in
      var output = CodedOutput(buffer)
      for record in records where !record.key.bytes.isEmpty {
        record.key.bytes.withUnsafeBytes { try? output.writeData($0) }
        record.value.withUnsafeBytes { try? output.writeData($0) }
      }
    }
    return PreparedData(encoded: encoded, totalSize: itemSizeHolderSize + containerSize)
  }

  /// Grows the file if the rewritten data, `newSize` more bytes, and room for future writes would
  /// not fit, then rewrites it (`expandAndWriteBack`).
  private mutating func expandAndWriteBack(
    _ newSize: Int,
    _ prepared: PreparedData,
    needSync: Bool = true
  ) -> Bool {
    var fileSize = self.file.size
    let sizeOfDic = prepared.totalSize
    let maxSize = Int.max
    if sizeOfDic > maxSize - fixed32Size || newSize > maxSize - fixed32Size - sizeOfDic {
      return false
    }
    let lenNeeded = sizeOfDic + fixed32Size + newSize
    let nowDicCount = self.indexCount
    let laterDicCount = max(1, nowDicCount + 1)
    let avgItemSize = lenNeeded / laterDicCount + (lenNeeded % laterDicCount != 0 ? 1 : 0)
    let futureItemCount = max(8, laterDicCount / 2)
    var futureUsage = 0
    if avgItemSize <= (maxSize - lenNeeded) / futureItemCount {
      futureUsage = avgItemSize * futureItemCount
    }
    let expectedUsage = lenNeeded + futureUsage
    var nextGrowthDeadline: MonotonicInstant?
    // Double the file when the rewrite would not fit, or would leave too little room.
    if lenNeeded >= fileSize || (needSync && expectedUsage >= fileSize) {
      repeat {
        if fileSize > maxSize / 2 {
          fileSize = max(fileSize, lenNeeded)
          break
        }
        fileSize *= 2
      } while expectedUsage >= fileSize
      guard self.file.truncate(to: fileSize), self.checkFileValid() else { return false }
    } else if needSync && fileSize < self.adaptiveGrowthLimit
      && self.crypter == nil && !self.enableKeyExpire
      && self.canReclaimQuarterOfFile(with: prepared)
    {
      // Grow only if this is the second qualifying compaction within one second.
      let now = MonotonicInstant.now()
      if let deadline = self.adaptiveGrowthDeadline, now < deadline {
        guard self.growForCompaction() else { return false }
      } else {
        nextGrowthDeadline = now.advanced(byNanoseconds: 1_000_000_000)
      }
    }

    guard self.doFullWriteBack(prepared, needSync: needSync) else { return false }
    self.adaptiveGrowthDeadline = nextGrowthDeadline
    return true
  }

  /// A denied extension can still compact in place. If remapping failed, the next
  /// operation must reload the store before using its index.
  private mutating func growForCompaction() -> Bool {
    // Written so that doubling cannot overflow. The file is smaller than the limit.
    let size = self.file.size
    let target = size > self.adaptiveGrowthLimit / 2 ? self.adaptiveGrowthLimit : size * 2
    if self.file.truncate(to: target) { return true }
    self.file.cleanMayflyFD()
    if self.checkFileValid() { return true }
    self.invalidateLoad()
    return false
  }

  // MARK: - Full write-back

  /// Rewrites the file with only each key's latest record (`fullWriteback`).
  ///
  /// - Parameters:
  ///   - encryption: The cryptor to encrypt the rewritten data with.
  ///   - onlyWhileExpire: Whether to rewrite only if some keys had expired.
  @discardableResult
  mutating func fullWriteback(
    encryption: WriteBackEncryption = .current,
    onlyWhileExpire: Bool = false
  ) -> Bool {
    if self.hasFullWriteback || self.needLoadFromFile {
      return true
    }
    guard self.checkFileValid(), self.checkWritable(), self.checkDecodable() else { return false }
    if self.enableKeyExpire {
      let expiredCount = self.filterExpiredKeys()
      if onlyWhileExpire && expiredCount == 0 {
        return true
      }
    }
    if self.indexCount == 0 {
      self.clearAll()
      return true
    }
    guard self.lockProcess(.exclusive) else { return false }
    defer { self.unlockProcess(.exclusive) }
    let prepared = self.prepareEncode()
    let sizeOfDic = prepared.totalSize
    guard sizeOfDic > 0 else { return false }
    let fileSize = self.file.size
    if sizeOfDic + fixed32Size <= fileSize {
      return self.doFullWriteBack(prepared, encryption: encryption)
    }
    // expandAndWriteBack() grows the file and rewrites it in one go.
    return self.expandAndWriteBack(sizeOfDic + fixed32Size - fileSize, prepared)
  }

  mutating func doFullWriteBack(
    _ prepared: PreparedData,
    encryption: WriteBackEncryption = .current,
    needSync: Bool = true
  ) -> Bool {
    // Any intervening rewrite, including an idle compaction, breaks the pair.
    self.adaptiveGrowthDeadline = nil
    let totalSize = prepared.totalSize
    // There are no previous records to protect on the first write.
    let journal: RewriteJournal?
    if self.actualSize > 0 {
      guard let preparedJournal = self.beginRewriteJournal() else {
        self.invalidateLoad()
        return false
      }
      journal = preparedJournal
    } else {
      journal = nil
    }
    var encrypter: AESCryptor?
    switch encryption {
    case .current: encrypter = self.crypter
    case .plain: encrypter = nil
    case .new(let crypter): encrypter = crypter
    }
    let newIV = encrypter != nil ? AESCryptor.randomIVBytes() : nil
    encrypter?.resetIV(newIV)
    self.output = OutputState(position: 0, size: self.file.size - fixed32Size)
    if let decrypter = self.crypter {
      self.memmoveCryptDictionary(decrypter: decrypter, encrypter: &encrypter, prepared: prepared)
    } else if let encoded = prepared.encoded {
      self.fullWriteBackWholeData(encoded)
      if encrypter != nil {
        let data = self.file.memory! + fixed32Size
        encrypter!.encrypt(data, data, count: totalSize)
      }
    } else {
      self.memmoveDictionary(totalSize: totalSize, encrypter: &encrypter)
    }
    if case .current = encryption {
      // The store goes on appending to the stream the rewrite ended.
      self.crypter = encrypter
    }
    self.file.didChange(fixed32Size..<fixed32Size + totalSize)
    self.actualSize = totalSize
    if journal != nil && !self.file.syncToDrive() {
      self.invalidateLoad()
      return false
    }
    self.recalculateCRCDigest(encryption: encryption, iv: newIV, deferSequence: journal != nil)
    if let journal {
      guard self.finishRewrite(journal) else { return false }
    } else if needSync && !self.sync() {
      self.invalidateLoad()
      return false
    }
    self.hasFullWriteback = true
    return true
  }

  /// Rewrites the data from the records already in the file, moving them towards the start in the
  /// order they are in (`memmoveDictionary`).
  private mutating func memmoveDictionary(totalSize: Int, encrypter: inout AESCryptor?) {
    let base = self.file.memory! + fixed32Size
    let originPosition = self.output!.position
    var writePosition = originPosition + itemSizeHolderSize
    if !self.dic.isEmpty {
      let sorted = self.dic.slotsInRecordOrder()
      // Merge neighbouring records so they move together.
      var sectionStart = -1
      var sectionSize = 0
      func moveSection() {
        guard sectionSize > 0 else { return }
        // The ranges can overlap, as they do in place.
        memmove(base + writePosition, base + sectionStart, sectionSize)
        writePosition += sectionSize
      }
      for slot in sorted {
        let location = self.dic.location(at: slot)
        if Int(location.offset) == sectionStart + sectionSize {
          sectionSize += location.size
        } else {
          moveSection()
          sectionStart = Int(location.offset)
          sectionSize = location.size
        }
      }
      moveSection()
      // Encrypting plain text invalidates the index, which is loaded again afterwards.
      if encrypter == nil {
        var offset = itemSizeHolderSize
        for slot in sorted {
          var location = self.dic.location(at: slot)
          location.offset = UInt32(offset)
          offset += location.size
          self.dic.setLocation(location, at: slot)
        }
      }
    }
    // The placeholder where a container's size would be.
    try? self.withOutput { (output) throws(CodingError) in
      try output.writeUInt32(Self.randomItemSizeHolder(size: itemSizeHolderSize))
    }
    let writtenSize = writePosition - originPosition
    encrypter?.encrypt(base + originPosition, base + originPosition, count: writtenSize)
    self.output!.position += writtenSize - itemSizeHolderSize
  }

  /// Rewrites the data from encoded records (`fullWriteBackWholeData`).
  private mutating func fullWriteBackWholeData(_ records: [UInt8]) {
    try? self.withOutput { (output) throws(CodingError) in
      try output.writeUInt32(Self.randomItemSizeHolder(size: itemSizeHolderSize))
      records.withUnsafeBytes { try? output.writeRawData($0) }
    }
  }

  /// Rewrites the file from an encoded list of keys and values, then forgets the index so the
  /// next operation loads the result (`doFullWriteBack(MMKVVector)`).
  mutating func doFullWriteBack(_ records: [(key: StoreKey, value: [UInt8])]) -> Bool {
    let prepared = self.prepareEncode(records)
    // The index must be emptied before the rewrite and after encoding.
    self.dic.removeAll()
    self.dicCrypt.removeAll()
    let didWriteBack =
      prepared.totalSize + fixed32Size <= self.file.size
      ? self.doFullWriteBack(prepared) : self.expandAndWriteBack(0, prepared)
    self.clearMemoryCache()
    return didWriteBack
  }

  // MARK: - Metadata

  /// Records the data's size and checksum, increasing the sequence after a full rewrite so other
  /// processes load everything again (`writeActualSize`).
  ///
  /// - Parameter encryption: What a full rewrite encrypted the data with.
  mutating func writeActualSize(
    _ size: Int,
    crcDigest: UInt32,
    iv: InlineBytes16?,
    increaseSequence: Bool,
    deferSequence: Bool = false,
    encryption: WriteBackEncryption = .current
  ) {
    if self.isReadOnly {
      return
    }
    if !increaseSequence && self.metaInfo.version < MetaInfo.Version.actualSize {
      self.oldStyleWriteActualSize(size)
    }
    guard self.metaFile.isFileValid else { return }
    var needsFullWrite = false
    self.actualSize = size
    self.metaInfo.actualSize = UInt32(truncatingIfNeeded: size)
    self.crcDigest = crcDigest
    self.metaInfo.crcDigest = crcDigest
    if self.metaInfo.version < MetaInfo.Version.sequence {
      self.metaInfo.version = MetaInfo.Version.sequence
      needsFullWrite = true
    }
    if let iv {
      self.metaInfo.rawVector = iv
      if self.metaInfo.version < MetaInfo.Version.randomIV {
        self.metaInfo.version = MetaInfo.Version.randomIV
      }
      needsFullWrite = true
    }
    if increaseSequence {
      // This instance rewrote the file, which can change any record's bytes, so the
      // fingerprints are built again at the end of the operation.
      self.changeTracker = nil
      if !deferSequence { self.metaInfo.sequence &+= 1 }
      let encrypter: AESCryptor? =
        switch encryption {
        case .current: self.crypter
        case .plain: nil
        case .new(let crypter): crypter
        }
      // An empty store takes any key, as its first write encrypts with a new IV.
      self.metaInfo.recordKeyCheck(of: size > 0 ? encrypter : nil)
      self.metaInfo.lastActualSize = UInt32(truncatingIfNeeded: size)
      self.metaInfo.lastCRCDigest = crcDigest
      if self.metaInfo.version < MetaInfo.Version.actualSize {
        self.metaInfo.version = MetaInfo.Version.actualSize
      }
      needsFullWrite = true
    }
    if self.metaInfo.version < MetaInfo.Version.flag {
      self.metaInfo.flags = 0
      self.metaInfo.version = MetaInfo.Version.flag
      needsFullWrite = true
    }
    if needsFullWrite {
      self.metaInfo.write(to: self.metaFile.memory!)
    } else {
      self.metaInfo.writeCRCAndActualSize(to: self.metaFile.memory!)
    }
    self.metaFile.didChange(0..<MetaInfo.size)
    self.writeBackChanges()
  }

  /// Writes what changed in memory to the files, where they are not mapped.
  ///
  /// The data goes first, and the metadata only once the file has the data. A process that stops
  /// in between leaves metadata that describes the records before the last one, which are intact.
  mutating func writeBackChanges() {
    #if os(WASI)
      if self.file.writeBack() { _ = self.metaFile.writeBack() }
    #endif
  }

  /// Writes the size into the data file's header, where versions before 3 keep it.
  mutating func oldStyleWriteActualSize(_ size: Int) {
    self.actualSize = size
    self.file.memory!.storeBytes(of: UInt32(truncatingIfNeeded: size).littleEndian, as: UInt32.self)
    self.file.didChange(0..<fixed32Size)
  }

  /// Computes the checksum of the whole data, then records it with the size.
  private mutating func recalculateCRCDigest(
    encryption: WriteBackEncryption,
    iv: InlineBytes16?,
    deferSequence: Bool
  ) {
    guard let memory = self.file.memory else { return }
    self.crcDigest = CRC32.checksum(
      0,
      UnsafeRawBufferPointer(start: memory + fixed32Size, count: self.actualSize)
    )
    self.writeActualSize(
      self.actualSize,
      crcDigest: self.crcDigest,
      iv: iv,
      increaseSequence: true,
      deferSequence: deferSequence,
      encryption: encryption
    )
  }

  mutating func updateCRCDigest(_ bytes: UnsafeRawBufferPointer) {
    self.crcDigest = CRC32.checksum(self.crcDigest, bytes)
    self.writeActualSize(
      self.actualSize,
      crcDigest: self.crcDigest,
      iv: nil,
      increaseSequence: false
    )
  }

  // MARK: - Trimming and clearing

  /// Compacts the file and shrinks it by halves while it is more than twice its data, but not below
  /// the expected capacity (`trim`).
  mutating func trim() {
    guard self.checkWritable() else { return }
    guard self.lockProcess(.exclusive) else { return }
    defer { self.unlockProcess(.exclusive) }
    self.checkLoadData(checkingFileSize: true)
    guard self.checkFileValid() else { return }
    self.adaptiveGrowthDeadline = nil
    if self.actualSize == 0 {
      self.clearAll()
      return
    } else if self.file.size <= self.expectedCapacity {
      return
    }
    guard self.fullWriteback() else { return }
    let oldSize = self.file.size
    var fileSize = oldSize
    while fileSize / 2 > self.actualSize + fixed32Size {
      fileSize /= 2
    }
    fileSize = max(fileSize, self.expectedCapacity)
    if oldSize == fileSize {
      return
    }
    guard self.file.truncate(to: fileSize) else { return }
    self.output = OutputState(position: self.actualSize, size: self.file.size - fixed32Size)
    // Unlike the C++ core, a shared store starts a new sequence whenever it shrinks. The write-back
    // above starts one only if it ran. When the records were already written back, another
    // instance with the file open would keep its larger mapping and crash appending past the new
    // end of the file.
    if self.isMultiProcess {
      self.writeActualSize(
        self.actualSize,
        crcDigest: self.crcDigest,
        iv: nil,
        increaseSequence: true
      )
      self.metaFile.msync(synchronously: true)
    }
  }

  /// Removes every key, shrinking the file back to the expected capacity unless `keepSpace`
  /// (`clearAll`).
  mutating func clearAll(keepSpace: Bool = false) {
    guard self.checkWritable() else { return }
    guard self.lockProcess(.exclusive) else { return }
    defer { self.unlockProcess(.exclusive) }
    self.checkLoadData(checkingFileSize: true)
    guard self.checkFileValid() else { return }
    if self.file.size == self.expectedCapacity && self.actualSize == 0 {
      return
    }
    // An encrypted store starts a new stream.
    let newIV = self.crypter != nil ? AESCryptor.randomIVBytes() : nil
    self.crypter?.resetIV(newIV)
    // The metadata says the store is empty before the file shrinks. The C++ core shrinks first,
    // and a process that stops in between leaves metadata describing data that is gone.
    self.writeActualSize(0, crcDigest: 0, iv: newIV, increaseSequence: true)
    self.metaFile.msync(synchronously: true)
    if !keepSpace {
      self.file.truncate(to: self.expectedCapacity)
    }
    self.clearMemoryCache(keepSpace: keepSpace)
    self.loadFromFile()
  }
}
