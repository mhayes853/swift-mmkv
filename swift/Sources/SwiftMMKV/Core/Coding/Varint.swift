// The sizes of protobuf encodings, from MMKV's PBUtility.h and PBUtility.cpp.

/// The number of bytes a varint encoding of `value` takes (`pbRawVarint32Size`).
@inlinable
func pbRawVarint32Size(_ value: UInt32) -> Int {
  if value & (0xffff_ffff << 7) == 0 { return 1 }
  if value & (0xffff_ffff << 14) == 0 { return 2 }
  if value & (0xffff_ffff << 21) == 0 { return 3 }
  if value & (0xffff_ffff << 28) == 0 { return 4 }
  return 5
}

/// The number of bytes a varint encoding of `value` takes (`pbUInt64Size`).
@inlinable
func pbUInt64Size(_ value: UInt64) -> Int {
  var size = 1
  var remaining = value >> 7
  while remaining != 0 {
    size += 1
    remaining >>= 7
  }
  return size
}

/// The size of an `int32` field, which a negative value sign-extends to ten bytes (`pbInt32Size`).
@inlinable
func pbInt32Size(_ value: Int32) -> Int {
  value >= 0 ? pbRawVarint32Size(UInt32(value)) : 10
}

/// The size of a little-endian 32-bit field, such as a float or an expiry time.
let fixed32Size = 4

/// The size of a little-endian 64-bit field, such as a double.
let fixed64Size = 8

/// Writes `value` as a varint at `dest`, returning the number of bytes written. The caller must
/// ensure `dest` has enough room.
@inline(__always)
func writeVarintUnchecked(_ value: UInt64, to dest: UnsafeMutableRawPointer) -> Int {
  if value < 0x80 {
    dest.storeBytes(of: UInt8(value), as: UInt8.self)
    return 1
  }
  var bits = value
  var written = 0
  while bits > 0x7f {
    dest.storeBytes(
      of: UInt8(truncatingIfNeeded: bits & 0x7f) | 0x80,
      toByteOffset: written,
      as: UInt8.self
    )
    written += 1
    bits >>= 7
  }
  dest.storeBytes(of: UInt8(bits), toByteOffset: written, as: UInt8.self)
  return written + 1
}
