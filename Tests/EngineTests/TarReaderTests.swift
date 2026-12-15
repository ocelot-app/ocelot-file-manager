import XCTest

/// Tar headers carry numbers the reader adds to offsets; every one of them is
/// bounded before arithmetic, so a crafted header is a corrupt-archive error.
final class TarReaderTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// One 512-byte ustar header with a valid checksum. `sizeField` replaces
  /// the 12-byte size field verbatim when given (base-256 fixtures).
  private func header(
    name: String, size: Int64 = 0, typeFlag: UInt8 = UInt8(ascii: "0"), sizeField: [UInt8]? = nil
  ) -> Data {
    var block = [UInt8](repeating: 0, count: TarReader.blockSize)
    let nameBytes = Array(name.utf8.prefix(100))
    block.replaceSubrange(0..<nameBytes.count, with: nameBytes)
    block.replaceSubrange(100..<108, with: Array("0000644\0".utf8))
    block.replaceSubrange(108..<116, with: Array("0000000\0".utf8))
    block.replaceSubrange(116..<124, with: Array("0000000\0".utf8))
    let sizeBytes = sizeField ?? Array((String(size, radix: 8).leftPadded(to: 11) + "\0").utf8)
    block.replaceSubrange(124..<(124 + sizeBytes.count), with: sizeBytes)
    block.replaceSubrange(136..<148, with: Array("00000000000\0".utf8))
    block[156] = typeFlag
    block.replaceSubrange(257..<263, with: Array("ustar\0".utf8))
    block.replaceSubrange(263..<265, with: Array("00".utf8))
    block.replaceSubrange(148..<156, with: Array(repeating: UInt8(ascii: " "), count: 8))
    let sum = block.reduce(0) { $0 + Int($1) }
    block.replaceSubrange(
      148..<155, with: Array((String(sum, radix: 8).leftPadded(to: 6) + "\0").utf8))
    return Data(block)
  }

  private func padded(_ data: Data) -> Data {
    let remainder = data.count % TarReader.blockSize
    return remainder == 0 ? data : data + Data(count: TarReader.blockSize - remainder)
  }

  private func tar(_ name: String, _ blocks: [Data]) throws -> URL {
    let url = sandbox.root.appendingPathComponent(name)
    try (blocks.reduce(Data(), +) + Data(count: TarReader.blockSize * 2)).write(to: url)
    return url
  }

  private func assertCorrupt(
    _ url: URL, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertThrowsError(
      try TarReader(fileURL: url, format: .tar).readEntries(), message, file: file, line: line
    ) { error in
      guard case ArchiveReadError.corrupt? = error as? ArchiveReadError else {
        return XCTFail("\(message): \(error)", file: file, line: line)
      }
    }
  }

  func testWellFormedHeadersList() throws {
    let data = Data("hello".utf8)
    let archive = try tar(
      "ok.tar",
      [
        header(name: "a.txt", size: 5), padded(data),
        header(name: "dir/", typeFlag: UInt8(ascii: "5")),
      ])
    let entries = try TarReader(fileURL: archive, format: .tar).readEntries()
    XCTAssertEqual(entries.map(\.path), ["a.txt", "dir/"])
    XCTAssertEqual(entries[0].size, 5)
    let out = sandbox.root.appendingPathComponent("a.out")
    try TarReader(fileURL: archive, format: .tar).extract(
      entries[0], to: out, password: nil, progress: { _ in })
    XCTAssertEqual(try Data(contentsOf: out), data)
  }

  func testBase256SizeNearInt64MaxIsCorruptNotATrap() throws {
    // GNU base-256: high bit set, then the value big-endian; 0x7F FF… is Int64.max.
    let sizeField = [UInt8(0x80), 0x00, 0x00, 0x00, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    let archive = try tar("base256.tar", [header(name: "a.txt", sizeField: sizeField)])
    try assertCorrupt(archive, "a size the rounding would overflow")
    let pebibyte = [UInt8(0x80), 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    let largest = try tar("pib.tar", [header(name: "a.txt", sizeField: pebibyte)])
    XCTAssertEqual(
      try TarReader(fileURL: largest, format: .tar).readEntries().first?.size,
      TarReader.maxEntrySize,
      "the largest plausible size still lists; the data is simply missing")
    XCTAssertTrue(TarReader.isPlausibleSize(TarReader.maxEntrySize))
    XCTAssertFalse(TarReader.isPlausibleSize(TarReader.maxEntrySize + 1))
    XCTAssertFalse(TarReader.isPlausibleSize(-1))
  }

  func testPaxSizeRecordsAreBoundedLikeTheHeaderField() throws {
    for value in ["9223372036854775807", "-1", "1125899906842625"] {
      let record = "size=\(value)\n"
      // the length counts itself: 2 digits + space here
      let line = "\(record.utf8.count + 3) \(record)"
      let pax = Data(line.utf8)
      let archive = try tar(
        "pax-\(value).tar",
        [
          header(name: "x", size: Int64(pax.count), typeFlag: UInt8(ascii: "x")), padded(pax),
          header(name: "a.txt"),
        ])
      try assertCorrupt(archive, "pax size \(value)")
    }
  }

  func testTooManyEntriesIsRefusedBeforeTheListGrows() throws {
    let archive = try tar("many.tar", (0..<4).map { header(name: "f\($0)") })
    XCTAssertEqual(
      try TarReader(fileURL: archive, format: .tar, maxEntries: 4).readEntries().count, 4)
    XCTAssertThrowsError(
      try TarReader(fileURL: archive, format: .tar, maxEntries: 3).readEntries(), "one past the cap"
    ) { error in
      guard case ArchiveReadError.corrupt? = error as? ArchiveReadError else {
        return XCTFail("\(error)")
      }
    }
  }

  func testAFailedExtractionLeavesNoPartialFile() throws {
    // Ten bytes declared, five present, no end-of-archive blocks.
    let url = sandbox.root.appendingPathComponent("short.tar")
    try (header(name: "a.txt", size: 10) + Data("12345".utf8)).write(to: url)
    let entries = try TarReader(fileURL: url, format: .tar).readEntries()
    XCTAssertEqual(entries.map(\.size), [10])
    let out = sandbox.root.appendingPathComponent("out/a.txt")
    XCTAssertThrowsError(
      try TarReader(fileURL: url, format: .tar).extract(
        entries[0], to: out, password: nil, progress: { _ in }))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: out.path),
      "a half file would pass for the entry next time")
  }

  func testAPaxTimeThatIsNotANumberIsIgnored() throws {
    let record = "mtime=nan\n"
    let pax = Data("\(record.utf8.count + 3) \(record)".utf8)
    let url = try tar(
      "pax-nan.tar",
      [
        header(name: "x", size: Int64(pax.count), typeFlag: UInt8(ascii: "x")), padded(pax),
        header(name: "a.txt"), Data(count: TarReader.blockSize * 2),
      ])
    let entries = try TarReader(fileURL: url, format: .tar).readEntries()
    XCTAssertEqual(entries.map(\.path), ["a.txt"])
    XCTAssertEqual(
      entries[0].modified, Date(timeIntervalSince1970: 0),
      "nan is not a date: the header's own time stands")
  }
}

extension String {
  fileprivate func leftPadded(to width: Int) -> String {
    count >= width ? self : String(repeating: "0", count: width - count) + self
  }

}
