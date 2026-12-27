import XCTest

/// Zip archives past 4 GB written without ZIP64: offsets, sizes and the entry
/// count keep only their low bits. The archive over 4 GB is a sparse file, so
/// its hole costs no disk and is never read.
final class ZipReaderWrappedTests: XCTestCase {
  var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  // MARK: Writing a zip by hand

  private struct Stored {
    let name: String
    let crc: UInt32
    let size: UInt64
    let offset: UInt64
  }

  private func le16(_ value: UInt64) -> Data {
    withUnsafeBytes(of: UInt16(truncatingIfNeeded: value).littleEndian) { Data($0) }
  }
  private func le32(_ value: UInt64) -> Data {
    withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian) { Data($0) }
  }

  private func localHeader(name: String, crc: UInt32, size: UInt64) -> Data {
    var data = le32(0x0403_4B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21)
    data += le32(UInt64(crc)) + le32(size) + le32(size)
    return data + le16(UInt64(name.utf8.count)) + le16(0) + Data(name.utf8)
  }

  /// Sizes and offsets go in truncated to 32 bits, as such writers store them.
  private func centralHeader(_ entry: Stored) -> Data {
    var data = le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0)
    data += le16(0x21) + le32(UInt64(entry.crc)) + le32(entry.size) + le32(entry.size)
    data += le16(UInt64(entry.name.utf8.count)) + le16(0) + le16(0) + le16(0) + le16(0)
    return data + le32(0) + le32(entry.offset) + Data(entry.name.utf8)
  }

  private func endRecord(count: UInt64, size: UInt64, offset: UInt64) -> Data {
    le32(0x0605_4B50) + le16(0) + le16(0) + le16(count) + le16(count) + le32(size)
      + le32(offset) + le16(0)
  }

  /// The 64-bit offset is the archive's word: one near the largest number
  /// must not trap where the header's length is added to it.
  func testAnOffsetNearTheLargestNumberIsNotATrap() throws {
    let name = "a.txt"
    var record = centralHeader(Stored(name: name, crc: 0, size: 5, offset: 0xFFFF_FFFF))
    let field = le16(1) + le16(8) + withUnsafeBytes(of: (UInt64.max - 4).littleEndian) { Data($0) }
    record.replaceSubrange(30..<32, with: le16(UInt64(field.count)))
    record += field
    let archive = folder.appendingPathComponent("hostile.zip")
    FileManager.default.createFile(atPath: archive.path, contents: nil)
    let handle = try FileHandle(forWritingTo: archive)
    let directoryAt = UInt64(1 << 32) + 1_000
    try handle.seek(toOffset: directoryAt)
    try handle.write(
      contentsOf: record + endRecord(count: 1, size: UInt64(record.count), offset: directoryAt))
    try handle.close()
    // Listed or refused, but it comes back.
    _ = try? ZipReader(fileURL: archive).readEntries()
  }

  // MARK: The extraction sink

  func testTheSinkAcceptsTheDeclaredSizePlusWholeWrapsAndNothingElse() throws {
    func written(_ count: Int, limit: Int64) throws {
      var sink = try ExtractionSink(
        destination: folder.appendingPathComponent("out"), declaredSize: 10,
        wrappingEvery: 16, upTo: limit)
      try sink.write(Data(count: count))
      try sink.closeCheckingSize()
    }
    XCTAssertNoThrow(try written(10, limit: 100))
    XCTAssertNoThrow(try written(26, limit: 100), "declared plus one wrap")
    XCTAssertNoThrow(try written(42, limit: 100), "plus two")
    XCTAssertThrowsError(try written(27, limit: 100), "not a whole wrap")
    XCTAssertThrowsError(try written(9, limit: 100), "short")
    XCTAssertThrowsError(try written(42, limit: 30), "past the hard limit")
    var exact = try ExtractionSink(
      destination: folder.appendingPathComponent("exact"), declaredSize: 10)
    XCTAssertThrowsError(try exact.write(Data(count: 11)), "exact sizes still cap at once")
  }

  // MARK: Recovering values

  func testWrappedValuesAreRecoveredFromTheLayout() {
    let wrap = ZipReader.wrapModulus
    XCTAssertEqual(ZipReader.largest(1_000, notAbove: wrap + 2_000), wrap + 1_000)
    XCTAssertEqual(ZipReader.largest(1_000, notAbove: 1_500), 1_000)
    XCTAssertEqual(ZipReader.largest(3_000, notAbove: 1_500), 3_000, "does not fit: unchanged")
    XCTAssertEqual(ZipReader.smallest(1_000, notBelow: wrap), wrap + 1_000)
    XCTAssertEqual(ZipReader.smallest(1_000, notBelow: 500), 1_000)
    XCTAssertEqual(ZipReader.smallest(wrap + 5, notBelow: 3 * wrap), wrap + 5, "64-bit: exact")
    let end = wrap + 500
    XCTAssertEqual(
      ZipReader.recoveredDirectoryOffset(declared: 400, size: 100, endRecordAt: end), wrap + 400)
    XCTAssertEqual(
      ZipReader.recoveredDirectoryOffset(declared: 399, size: 100, endRecordAt: end), 399)
    XCTAssertEqual(
      ZipReader.recoveredDirectoryOffset(declared: 400, size: 100, endRecordAt: 500), 400,
      "below 4 GB the declared offset stands")
  }

  // MARK: A sparse archive over 4 GB

  func testAnArchivePastFourGigabytesListsTrueSizesAndExtractsTheEntryAfterIt() throws {
    let bigSize = ZipReader.wrapModulus + 1_000
    let big = Stored(name: "big.bin", crc: 0, size: bigSize, offset: 0)
    let afterOffset = UInt64(localHeader(name: big.name, crc: 0, size: bigSize).count) + bigSize
    let text = Data("hello".utf8)
    let after = Stored(
      name: "after.txt", crc: CRC32.checksum(text), size: UInt64(text.count), offset: afterOffset)
    let afterRecord = localHeader(name: after.name, crc: after.crc, size: after.size) + text
    let directoryOffset = afterOffset + UInt64(afterRecord.count)
    let directory = centralHeader(big) + centralHeader(after)

    let zip = folder.appendingPathComponent("wrapped.zip")
    XCTAssertTrue(FileManager.default.createFile(atPath: zip.path, contents: nil))
    let handle = try FileHandle(forWritingTo: zip)
    try handle.write(contentsOf: localHeader(name: big.name, crc: 0, size: bigSize))
    try handle.seek(toOffset: afterOffset)  // the big entry's bytes stay a hole
    try handle.write(contentsOf: afterRecord + directory)
    try handle.write(
      contentsOf: endRecord(count: 2, size: UInt64(directory.count), offset: directoryOffset))
    try handle.close()

    let reader = try ZipReader(fileURL: zip)
    let entries = try reader.readEntries()
    XCTAssertEqual(entries.map(\.path), ["big.bin", "after.txt"])
    XCTAssertEqual(entries[0].size, Int64(bigSize), "a stored size is its compressed size")
    guard case .zip(let offset, _, _, _, let compressed, _) = entries[1].locator else {
      return XCTFail("zip locator")
    }
    XCTAssertEqual(offset, afterOffset, "the offset past 4 GB is recovered")
    XCTAssertEqual(compressed, UInt64(text.count))
    let out = folder.appendingPathComponent("after.txt")
    try reader.extract(entries[1], to: out, password: nil) { _ in }
    XCTAssertEqual(try Data(contentsOf: out), text)
  }

  // MARK: The entry count

  func testACountThatWrappedAt16BitsStillListsEveryEntry() throws {
    let count = ZipReader.countModulus + 1
    var directory = Data()
    for index in 0..<count {
      directory += centralHeader(Stored(name: "f\(index)", crc: 0, size: 0, offset: 0))
    }
    let zip = folder.appendingPathComponent("many.zip")
    let file = directory + endRecord(count: UInt64(count), size: UInt64(directory.count), offset: 0)
    try file.write(to: zip)
    XCTAssertEqual(try ZipReader(fileURL: zip).readEntries().count, count)
  }
}
