import XCTest

/// The checksum zip keeps for every entry: the standard check values, and
/// the same result whatever the chunks it arrives in.
final class CRC32Tests: XCTestCase {
  func testTheStandardCheckValues() {
    XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    XCTAssertEqual(CRC32.checksum(Data()), 0)
    XCTAssertEqual(
      CRC32.checksum(Data("The quick brown fox jumps over the lazy dog".utf8)), 0x414F_A339)
  }

  func testChunksOfAnySizeGiveTheSameChecksum() {
    var generator = SystemRandomNumberGenerator()
    let data = Data((0..<100_003).map { _ in UInt8.random(in: 0...255, using: &generator) })
    let whole = CRC32.checksum(data)
    for chunk in [1, 7, 8, 4_096, 65_536] {
      var crc = CRC32()
      var offset = 0
      while offset < data.count {
        let end = min(offset + chunk, data.count)
        crc.update(data[offset..<end])
        offset = end
      }
      XCTAssertEqual(crc.value, whole, "chunks of \(chunk)")
    }
  }

  func testAnEmptyUpdateChangesNothing() {
    var crc = CRC32()
    crc.update(Data("abc".utf8))
    let before = crc.value
    crc.update(Data())
    XCTAssertEqual(crc.value, before)
  }
}
