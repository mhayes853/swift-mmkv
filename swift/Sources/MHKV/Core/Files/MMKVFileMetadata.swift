// E2E/Durability must inspect a file pair without opening the store. Even a validity
// check through MMKVDirectory can recover the journal and destroy the interruption evidence.
@_spi(DurabilityTesting)
public struct MMKVFileMetadata: Equatable, Sendable {
  private var info: MetaInfo

  public static let size = MetaInfo.size

  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= Self.size else { return nil }
    self.info = MetaInfo(reading: bytes.baseAddress!)
  }

  public var sequence: UInt32 {
    get { self.info.sequence }
    set { self.info.moveToSequence(newValue) }
  }

  public var actualSize: Int { storedSize(self.info.actualSize) }

  /// The published record bytes follow the four-byte file header.
  public func matches(_ file: UnsafeRawBufferPointer) -> Bool {
    let end = fixed32Size + self.actualSize
    guard file.count >= end else { return false }
    let records = UnsafeRawBufferPointer(rebasing: file[fixed32Size..<end])
    return CRC32.checksum(0, records) == self.info.crcDigest
  }
}
