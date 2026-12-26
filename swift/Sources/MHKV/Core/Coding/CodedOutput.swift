/// Writes MMKV's encoding into a fixed region of memory, as `CodedOutputData` does.
///
/// Every write checks that it fits, and throws ``CodingError/outOfSpace`` rather than writing
/// past the end.
struct CodedOutput {
  private let base: UnsafeMutableRawPointer
  let size: Int
  private(set) var position: Int

  /// Writes into `size` bytes at `base`, starting at `position`.
  init(base: UnsafeMutableRawPointer, size: Int, position: Int = 0) {
    self.base = base
    self.size = size
    self.position = position
  }

  init(_ buffer: UnsafeMutableRawBufferPointer) {
    self.init(
      base: buffer.baseAddress ?? UnsafeMutableRawPointer(bitPattern: 1)!,
      size: buffer.count
    )
  }

  private func requireSpace(_ length: Int) throws(CodingError) {
    if self.position > self.size || length > self.size - self.position {
      throw .outOfSpace
    }
  }

  // MARK: Raw

  mutating func writeRawByte(_ value: UInt8) throws(CodingError) {
    guard self.position < self.size else { throw .outOfSpace }
    self.base.storeBytes(of: value, toByteOffset: self.position, as: UInt8.self)
    self.position += 1
  }

  mutating func writeRawData(_ bytes: UnsafeRawBufferPointer) throws(CodingError) {
    try self.requireSpace(bytes.count)
    self.writeRawDataUnchecked(bytes)
  }

  private mutating func writeRawDataUnchecked(_ bytes: UnsafeRawBufferPointer) {
    if let source = bytes.baseAddress, bytes.count > 0 {
      (self.base + self.position).copyMemory(from: source, byteCount: bytes.count)
    }
    self.position += bytes.count
  }

  mutating func writeRawVarint32(_ bits: UInt32) throws(CodingError) {
    if self.position > self.size || self.size - self.position < 5 {
      try self.requireSpace(pbRawVarint32Size(bits))
    }
    self.position += writeVarintUnchecked(UInt64(bits), to: self.base + self.position)
  }

  mutating func writeRawVarint64(_ bits: UInt64) throws(CodingError) {
    if self.position > self.size || self.size - self.position < 10 {
      try self.requireSpace(pbUInt64Size(bits))
    }
    self.position += writeVarintUnchecked(bits, to: self.base + self.position)
  }

  mutating func writeRawLittleEndian32(_ bits: UInt32) throws(CodingError) {
    try self.requireSpace(4)
    self.base.storeBytes(of: bits.littleEndian, toByteOffset: self.position, as: UInt32.self)
    self.position += 4
  }

  mutating func writeRawLittleEndian64(_ bits: UInt64) throws(CodingError) {
    try self.requireSpace(8)
    self.base.storeBytes(of: bits.littleEndian, toByteOffset: self.position, as: UInt64.self)
    self.position += 8
  }

  // MARK: Fields

  mutating func writeBool(_ value: Bool) throws(CodingError) {
    try self.writeRawByte(value ? 1 : 0)
  }

  /// A negative value is sign-extended to a ten-byte varint, as protobuf's `int32` is.
  mutating func writeInt32(_ value: Int32) throws(CodingError) {
    if value >= 0 {
      try self.writeRawVarint32(UInt32(value))
    } else {
      try self.writeRawVarint64(UInt64(bitPattern: Int64(value)))
    }
  }

  mutating func writeUInt32(_ value: UInt32) throws(CodingError) {
    try self.writeRawVarint32(value)
  }

  mutating func writeInt64(_ value: Int64) throws(CodingError) {
    try self.writeRawVarint64(UInt64(bitPattern: value))
  }

  mutating func writeUInt64(_ value: UInt64) throws(CodingError) {
    try self.writeRawVarint64(value)
  }

  mutating func writeFloat(_ value: Float) throws(CodingError) {
    try self.writeRawLittleEndian32(value.bitPattern)
  }

  mutating func writeDouble(_ value: Double) throws(CodingError) {
    try self.writeRawLittleEndian64(value.bitPattern)
  }

  /// Writes `bytes` preceded by their length, as `writeData` and `writeString` do.
  mutating func writeData(_ bytes: UnsafeRawBufferPointer) throws(CodingError) {
    guard bytes.count <= maximumDataSize else { throw .outOfSpace }
    try self.requireSpace(pbRawVarint32Size(UInt32(bytes.count)) + bytes.count)
    self.position += writeVarintUnchecked(UInt64(bytes.count), to: self.base + self.position)
    self.writeRawDataUnchecked(bytes)
  }
}
