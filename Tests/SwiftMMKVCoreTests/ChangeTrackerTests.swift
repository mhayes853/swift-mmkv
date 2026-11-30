import Testing

@testable import _SwiftMMKVCore

@Suite struct ChangeTrackerTests {
  private func fingerprint(_ bytes: [UInt8]) -> UInt64 {
    bytes.withUnsafeBytes(ChangeTracker.fingerprint)
  }

  @Test func `A Value Of Up To Seven Bytes Is Its Own Fingerprint`() {
    #expect(self.fingerprint([0x2A]) == 0x0100_0000_0000_002A)
    #expect(
      self.fingerprint([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07]) == 0x0707_0605_0403_0201
    )
  }

  @Test func `Short Values That Differ Only In Length Have Different Fingerprints`() {
    let fingerprints = (1...7).map { self.fingerprint([UInt8](repeating: 0, count: $0)) }
    #expect(Set(fingerprints).count == 7)
  }

  @Test func `Every Short Value Of One Byte Has A Fingerprint Of Its Own`() {
    let fingerprints = (0...255).map { self.fingerprint([UInt8($0)]) }
    #expect(Set(fingerprints).count == 256)
  }

  @Test func `A Longer Value Is Fingerprinted By Its Hash`() {
    let value: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
    #expect(self.fingerprint(value) == self.fingerprint(value))
    #expect(self.fingerprint(value) != self.fingerprint([1, 2, 3, 4, 5, 6, 7, 9]))
    #expect(self.fingerprint(value) != self.fingerprint([1, 2, 3, 4, 5, 6, 7]))
  }
}
