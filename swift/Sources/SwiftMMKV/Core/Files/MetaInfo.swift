/// Sixteen inline bytes for an AES IV, stored without a heap allocation.
struct InlineBytes16: Equatable, Sendable {
  var storage: (UInt64, UInt64) = (0, 0)

  init() {}

  init(storage: (UInt64, UInt64)) {
    self.storage = storage
  }

  init(reading memory: UnsafeRawPointer) {
    withUnsafeMutableBytes(of: &self.storage) {
      $0.copyMemory(from: UnsafeRawBufferPointer(start: memory, count: 16))
    }
  }

  init(_ bytes: [UInt8]) {
    let count = min(bytes.count, 16)
    if count > 0 {
      bytes.withUnsafeBytes { source in
        withUnsafeMutableBytes(of: &self.storage) { dest in
          dest.copyMemory(from: UnsafeRawBufferPointer(start: source.baseAddress!, count: count))
        }
      }
    }
  }

  var bytes: [UInt8] {
    withUnsafeBytes(of: self.storage) { Array($0) }
  }

  func write(to memory: UnsafeMutableRawPointer) {
    withUnsafeBytes(of: self.storage) {
      memory.copyMemory(from: $0.baseAddress!, byteCount: 16)
    }
  }

  static func == (lhs: InlineBytes16, rhs: InlineBytes16) -> Bool {
    lhs.storage == rhs.storage
  }
}

/// Sixty-four inline bytes for `MetaInfo`'s sixteen reserved 32-bit words, stored without a heap
/// allocation.
struct InlineReserved64: Equatable, Sendable {
  var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
    0, 0, 0, 0, 0, 0, 0, 0
  )

  init() {}

  init(reading memory: UnsafeRawPointer) {
    withUnsafeMutableBytes(of: &self.storage) {
      $0.copyMemory(from: UnsafeRawBufferPointer(start: memory, count: 64))
    }
  }

  func write(to memory: UnsafeMutableRawPointer) {
    withUnsafeBytes(of: self.storage) {
      memory.copyMemory(from: $0.baseAddress!, byteCount: 64)
    }
  }

  static func == (lhs: InlineReserved64, rhs: InlineReserved64) -> Bool {
    lhs.storage.0 == rhs.storage.0 && lhs.storage.1 == rhs.storage.1
      && lhs.storage.2 == rhs.storage.2 && lhs.storage.3 == rhs.storage.3
      && lhs.storage.4 == rhs.storage.4 && lhs.storage.5 == rhs.storage.5
      && lhs.storage.6 == rhs.storage.6 && lhs.storage.7 == rhs.storage.7
  }
}

/// The contents of a store's `.crc` file, MMKV's `MMKVMetaInfo`, which the C++ core copies to and
/// from the file with `memcpy`. The layout is therefore the C struct's on a little-endian 64-bit
/// platform: 112 bytes, with the flags aligned to offset 104.
struct MetaInfo: Equatable, Sendable {
  /// The versions of the layout. Each adds to what the file records.
  enum Version {
    /// Records how many full write-backs there have been.
    static let sequence: UInt32 = 1
    /// Records a random IV for encryption.
    static let randomIV: UInt32 = 2
    /// Records the data's size here as well as with its checksum.
    static let actualSize: UInt32 = 3
    /// Records flags.
    static let flag: UInt32 = 4
    /// Every version from this one on means the file is in a suspicious state.
    static let holder: UInt32 = 7
  }

  enum Flag {
    /// The store has expiring keys, so every value ends with an expiry time.
    static let enableKeyExpire: UInt64 = 1 << 0
  }

  static let size = 112

  var crcDigest: UInt32 = 0
  var version: UInt32 = Version.sequence
  /// How many full write-backs there have been.
  var sequence: UInt32 = 0
  /// The IV of an encrypted store, kept inline.
  var rawVector = InlineBytes16()
  var actualSize: UInt32 = 0
  /// The size and checksum as of the last full write-back, which a damaged file falls back to.
  var lastActualSize: UInt32 = 0
  var lastCRCDigest: UInt32 = 0
  /// Sixteen reserved words that MMKV never sets but copies back unchanged, kept inline.
  var rawReserved = InlineReserved64()
  var flags: UInt64 = 0

  init() {}

  /// Reads the struct from the start of `memory`, which must hold at least ``size`` bytes.
  init(reading memory: UnsafeRawPointer) {
    func word(_ offset: Int) -> UInt32 { loadWord(memory, offset) }
    self.crcDigest = word(0)
    self.version = word(4)
    self.sequence = word(8)
    self.rawVector = InlineBytes16(reading: memory + 12)
    self.actualSize = word(28)
    self.lastActualSize = word(32)
    self.lastCRCDigest = word(36)
    self.rawReserved = InlineReserved64(reading: memory + 40)
    self.flags = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: 104, as: UInt64.self))
  }

  /// The fields that tell whether another process changed the data, read without the rest, so
  /// that checking for changes allocates nothing.
  struct Summary {
    var crcDigest: UInt32
    var sequence: UInt32
    var actualSize: UInt32

    init(reading memory: UnsafeRawPointer) {
      self.crcDigest = loadWord(memory, 0)
      self.sequence = loadWord(memory, 8)
      self.actualSize = loadWord(memory, 28)
    }

    /// Whether `metaInfo`, as an instance last loaded it, still describes the file: no process
    /// has written to it since.
    func describes(_ metaInfo: MetaInfo) -> Bool {
      self.sequence == metaInfo.sequence && self.crcDigest == metaInfo.crcDigest
        && self.actualSize == metaInfo.actualSize
    }
  }

  func hasFlag(_ flag: UInt64) -> Bool {
    self.flags & flag != 0
  }

  /// Writes the whole struct, as `MMKVMetaInfo::write` does, but in an order that suits a process
  /// stopping part way: the size and checksum after everything they depend on, such as the IV
  /// and the flags, and the sequence number last of all.
  func write(to memory: UnsafeMutableRawPointer) {
    func store(_ value: UInt32, _ offset: Int) {
      memory.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt32.self)
    }
    store(self.version, 4)
    self.rawVector.write(to: memory + 12)
    store(self.lastActualSize, 32)
    store(self.lastCRCDigest, 36)
    self.rawReserved.write(to: memory + 40)
    memory.storeBytes(of: self.flags.littleEndian, toByteOffset: 104, as: UInt64.self)
    store(self.actualSize, 28)
    store(self.crcDigest, 0)
    store(self.sequence, 8)
  }

  /// Writes only the sequence number.
  func writeSequence(to memory: UnsafeMutableRawPointer) {
    memory.storeBytes(of: self.sequence.littleEndian, toByteOffset: 8, as: UInt32.self)
  }

  /// Writes only the last confirmed size and checksum.
  func writeLastConfirmed(to memory: UnsafeMutableRawPointer) {
    memory.storeBytes(of: self.lastActualSize.littleEndian, toByteOffset: 32, as: UInt32.self)
    memory.storeBytes(of: self.lastCRCDigest.littleEndian, toByteOffset: 36, as: UInt32.self)
  }

  /// Writes only the checksum and the size, as `writeCRCAndActualSizeOnly` does.
  func writeCRCAndActualSize(to memory: UnsafeMutableRawPointer) {
    memory.storeBytes(of: self.crcDigest.littleEndian, toByteOffset: 0, as: UInt32.self)
    memory.storeBytes(of: self.actualSize.littleEndian, toByteOffset: 28, as: UInt32.self)
  }
}

/// The little-endian 32-bit word at `offset` bytes into `memory`.
private func loadWord(_ memory: UnsafeRawPointer, _ offset: Int) -> UInt32 {
  UInt32(littleEndian: memory.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
}
