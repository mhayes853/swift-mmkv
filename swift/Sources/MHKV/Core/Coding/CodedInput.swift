/// Reads MMKV's encoding from a region of memory, as `CodedInputData` does, including its
/// handling of malformed and truncated input.
struct CodedInput {
  private let base: UnsafeRawPointer
  let size: Int
  private(set) var position: Int

  init(base: UnsafeRawPointer, size: Int, position: Int = 0) {
    self.base = base
    self.size = size
    self.position = position
  }

  init(_ buffer: UnsafeRawBufferPointer) {
    self.init(base: buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, size: buffer.count)
  }

  var isAtEnd: Bool {
    self.position == self.size
  }

  mutating func seek(_ addedSize: Int) throws(CodingError) {
    guard self.position + addedSize <= self.size else { throw .truncated }
    self.position += addedSize
  }

  // MARK: Raw

  @inline(__always)
  mutating func readRawByte() throws(CodingError) -> Int8 {
    guard self.position != self.size else { throw .truncated }
    let byte = self.base.load(fromByteOffset: self.position, as: Int8.self)
    self.position += 1
    return byte
  }

  /// Reads a varint as a 32-bit value. A ten-byte varint, such as a negative `int32`, keeps its
  /// low 32 bits, and one longer than ten bytes is malformed.
  @inline(__always)
  mutating func readRawVarint32() throws(CodingError) -> Int32 {
    guard self.position < self.size else { throw .truncated }
    let first = self.base.load(fromByteOffset: self.position, as: Int8.self)
    self.position += 1
    if first >= 0 {
      return Int32(first)
    }
    return try self.readMultibyteVarint32(firstByte: first)
  }

  @inline(never)
  private mutating func readMultibyteVarint32(firstByte first: Int8) throws(CodingError) -> Int32 {
    var result = UInt32(UInt8(bitPattern: first) & 0x7f)
    for shift in stride(from: 7, through: 28, by: 7) {
      let byte = try self.readRawByte()
      result |= UInt32(UInt8(bitPattern: byte) & 0x7f) << shift
      if byte >= 0 {
        return Int32(bitPattern: result)
      }
    }
    // Discard the upper 32 bits of a 10-byte varint (such as a negative int32).
    for _ in 0..<5 {
      if try self.readRawByte() >= 0 {
        return Int32(bitPattern: result)
      }
    }
    throw .malformedVarint
  }

  @inline(__always)
  mutating func readRawLittleEndian32() throws(CodingError) -> UInt32 {
    guard self.size - self.position >= 4 else {
      // The C++ core reads byte by byte, so a short read consumes what is left before failing.
      self.position = self.size
      throw .truncated
    }
    let value = self.base.loadUnaligned(fromByteOffset: self.position, as: UInt32.self)
    self.position += 4
    return UInt32(littleEndian: value)
  }

  @inline(__always)
  mutating func readRawLittleEndian64() throws(CodingError) -> UInt64 {
    guard self.size - self.position >= 8 else {
      self.position = self.size
      throw .truncated
    }
    let value = self.base.loadUnaligned(fromByteOffset: self.position, as: UInt64.self)
    self.position += 8
    return UInt64(littleEndian: value)
  }

  // MARK: Fields

  mutating func readInt64() throws(CodingError) -> Int64 {
    var shift: Int64 = 0
    var result: Int64 = 0
    while shift < 64 {
      let byte = try self.readRawByte()
      result |= Int64(byte & 0x7f) << shift
      if byte & -0x80 == 0 {
        return result
      }
      shift += 7
    }
    throw .malformedVarint
  }

  mutating func readUInt64() throws(CodingError) -> UInt64 {
    UInt64(bitPattern: try self.readInt64())
  }

  @inline(__always)
  mutating func readInt32() throws(CodingError) -> Int32 {
    try self.readRawVarint32()
  }

  @inline(__always)
  mutating func readUInt32() throws(CodingError) -> UInt32 {
    UInt32(bitPattern: try self.readRawVarint32())
  }

  @inline(__always)
  mutating func readBool() throws(CodingError) -> Bool {
    try self.readRawVarint32() != 0
  }

  @inline(__always)
  mutating func readFloat() throws(CodingError) -> Float {
    Float(bitPattern: try self.readRawLittleEndian32())
  }

  @inline(__always)
  mutating func readDouble() throws(CodingError) -> Double {
    Double(bitPattern: try self.readRawLittleEndian64())
  }

  /// Reads a length-delimited field and returns where its bytes are, as `readString` and
  /// `readData` do. With `exactly`, the field must take up the rest of the input.
  @inline(__always)
  mutating func readLengthDelimited(exactly: Bool = false) throws(CodingError) -> Range<Int>
  {
    let length = storedSize(try self.readUInt32())
    let remaining = self.size - self.position
    guard exactly ? length == remaining : length <= remaining else { throw .invalidLength }
    let start = self.position
    self.position += length
    return start..<self.position
  }

  /// The bytes in `range`, which must come from this input.
  @inline(__always)
  func bytes(in range: Range<Int>) -> UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(start: self.base + range.lowerBound, count: range.count)
  }
}
