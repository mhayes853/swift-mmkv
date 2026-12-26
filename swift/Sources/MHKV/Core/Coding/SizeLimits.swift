// MMKV's files keep sizes in 32 unsigned bits. Where `Int` is 32 bits wide, as on an Apple Watch
// before Series 9, on 32-bit Android and on WebAssembly, half of those sizes do not fit in one, and
// converting them with `Int(_:)` stops the process.

/// The largest file the library works with: a whole number of pages of any size up to 64 KB, with
/// room left to add a header, a key and its lengths to an offset into it without overflowing.
var maximumFileSize: Int {
  @inline(__always) get { Int.max - 0x1_ffff }
}

/// The most bytes of data a store can hold: as many as the metadata's 32 bits can describe, and no
/// more than fit in a file of ``maximumFileSize``.
var maximumDataSize: Int {
  @inline(__always) get { min(Int(clamping: UInt32.max), maximumFileSize - 4) }
}

/// A size read from a file, for comparing with the size of what should hold that many bytes.
///
/// One too large for an `Int` becomes ``maximumFileSize``, which is larger than anything it is
/// compared with. So it is turned down as any other wrong size is, which a damaged file can hold.
@inline(__always)
func storedSize(_ size: UInt32) -> Int {
  min(Int(clamping: size), maximumFileSize)
}
