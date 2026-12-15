import XCTest

/// Zip headers are the archive's claim: every number in them is bounded
/// before it is added to anything, or a crafted file would stop the app.
final class ZipReaderTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Central-header fields a test may override; nil = the true value.
  private struct Override {
    var size: UInt32?
    var compressedSize: UInt32?
    var localHeaderOffset: UInt32?
    var extra = Data()
  }

  /// A ZIP64 end-of-central-directory record with the given directory numbers.
  private struct Zip64End {
    var entryCount: UInt64
    var size: UInt64
    var offset: UInt64
    /// Where the locator claims the record lives; nil = where it really is.
    var locatorOffset: UInt64?
  }

  private func le<T: FixedWidthInteger>(_ value: T) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
  }

  /// One stored entry per name, central headers with overrides, then a plain
  /// EOCD or a ZIP64 record + locator + sentinel EOCD.
  private func craft(
    _ name: String, entries: [(name: String, data: Data, override: Override)],
    zip64: Zip64End? = nil
  ) throws -> URL {
    var file = Data()
    var central = Data()
    for entry in entries {
      let nameBytes = Data(entry.name.utf8)
      let crc = CRC32.checksum(entry.data)
      let trueSize = UInt32(entry.data.count)
      let trueOffset = UInt32(file.count)
      var local = le(UInt32(0x0403_4B50))
      for field in [
        le(UInt16(20)), le(UInt16(0x0800)), le(UInt16(0)), le(UInt16(0)), le(UInt16(0)),
      ] { local.append(field) }
      for field in [
        le(crc), le(trueSize), le(trueSize), le(UInt16(nameBytes.count)), le(UInt16(0)),
      ] { local.append(field) }
      file.append(local + nameBytes + entry.data)
      var header = le(UInt32(0x0201_4B50))
      for field in [
        le(UInt16(45)), le(UInt16(45)), le(UInt16(0x0800)), le(UInt16(0)), le(UInt16(0)),
        le(UInt16(0)),
      ] { header.append(field) }
      header.append(le(crc))
      header.append(le(entry.override.compressedSize ?? trueSize))
      header.append(le(entry.override.size ?? trueSize))
      for field in [
        le(UInt16(nameBytes.count)), le(UInt16(entry.override.extra.count)), le(UInt16(0)),
        le(UInt16(0)), le(UInt16(0)),
      ] {
        header.append(field)
      }
      header.append(le(UInt32(0)))
      header.append(le(entry.override.localHeaderOffset ?? trueOffset))
      central.append(header + nameBytes + entry.override.extra)
    }
    let centralOffset = UInt64(file.count)
    file.append(central)
    if let zip64 {
      let recordOffset = UInt64(file.count)
      var record =
        le(UInt32(0x0606_4B50)) + le(UInt64(44)) + le(UInt16(45)) + le(UInt16(45)) + le(UInt32(0))
        + le(UInt32(0))
      record += le(zip64.entryCount) + le(zip64.entryCount) + le(zip64.size) + le(zip64.offset)
      file.append(record)
      file.append(
        le(UInt32(0x0706_4B50)) + le(UInt32(0)) + le(zip64.locatorOffset ?? recordOffset)
          + le(UInt32(1)))
      var end = le(UInt32(0x0605_4B50))
      for field in [le(UInt16(0)), le(UInt16(0)), le(UInt16(0xFFFF)), le(UInt16(0xFFFF))] {
        end.append(field)
      }
      end.append(le(UInt32(0xFFFF_FFFF)) + le(UInt32(0xFFFF_FFFF)) + le(UInt16(0)))
      file.append(end)
    } else {
      var end = le(UInt32(0x0605_4B50))
      for field in [
        le(UInt16(0)), le(UInt16(0)), le(UInt16(entries.count)), le(UInt16(entries.count)),
      ] { end.append(field) }
      end.append(le(UInt32(central.count)) + le(UInt32(centralOffset)) + le(UInt16(0)))
      file.append(end)
    }
    let url = sandbox.root.appendingPathComponent(name)
    try file.write(to: url)
    return url
  }

  private func assertRefused(
    _ url: URL, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try ZipReader(fileURL: url).readEntries(), message, file: file, line: line)
    { error in
      XCTAssertTrue(error is ArchiveReadError, "\(message): \(error)", file: file, line: line)
    }
  }

  func testZip64DirectoryNumbersNearTheLimitAreRefusedNotAdded() throws {
    let entry = (name: "a.txt", data: Data("hello".utf8), override: Override())
    let plain = try craft(
      "ok.zip", entries: [entry], zip64: Zip64End(entryCount: 1, size: 46 + 5, offset: 5 + 30 + 5))
    XCTAssertEqual(
      try ZipReader(fileURL: plain).readEntries().map(\.path), ["a.txt"],
      "a true ZIP64 record lists")

    let wrapped = try craft(
      "wrap.zip", entries: [entry],
      zip64: Zip64End(entryCount: 1, size: 100, offset: 0xFFFF_FFFF_FFFF_FF00))
    assertRefused(wrapped, "offset + size would wrap around")
    let farRecord = try craft(
      "far.zip", entries: [entry],
      zip64: Zip64End(entryCount: 1, size: 51, offset: 40, locatorOffset: UInt64.max))
    assertRefused(farRecord, "the locator points past the file")
    let pastEnd = try craft(
      "past.zip", entries: [entry], zip64: Zip64End(entryCount: 1, size: 51, offset: UInt64.max - 1)
    )
    assertRefused(pastEnd, "the directory offset is past the file")
  }

  func testZip64EntrySizesNearTheLimitListAndRefuseExtraction() throws {
    // ZIP64 extra field: uncompressed and compressed size both overflowed the 32-bit fields.
    let extra = le(UInt16(0x0001)) + le(UInt16(16)) + le(UInt64.max) + le(UInt64.max)
    let huge = Override(size: 0xFFFF_FFFF, compressedSize: 0xFFFF_FFFF, extra: extra)
    let zip = try craft(
      "huge.zip",
      entries: [("a.txt", Data("hello".utf8), huge), ("b.txt", Data("world".utf8), huge)])
    let entries = try ZipReader(fileURL: zip).readEntries()
    XCTAssertEqual(
      entries.map(\.size), [Int64.max, Int64.max], "declared sizes are clamped, not trusted")
    let index = ArchiveIndex(rawEntries: entries)
    XCTAssertEqual(
      index.totalSize, Int64.max, "two Int64.max sizes add up to a saturated total, not a trap")
    XCTAssertEqual(ArchiveEntry.totalFileSize(of: entries + entries), Int64.max)

    let target = sandbox.root.appendingPathComponent("out")
    XCTAssertThrowsError(
      try ZipReader(fileURL: zip).extract(entries[0], to: target, password: nil, progress: { _ in })
    ) {
      guard case ArchiveReadError.truncated? = $0 as? ArchiveReadError else {
        return XCTFail("\($0)")
      }
    }
  }

  func testLocalHeaderOffsetPastTheFileIsTruncatedNotAdded() throws {
    let extra = le(UInt16(0x0001)) + le(UInt16(8)) + le(UInt64.max - 8)
    let far = Override(localHeaderOffset: 0xFFFF_FFFF, extra: extra)
    let zip = try craft("far-local.zip", entries: [("a.txt", Data("hello".utf8), far)])
    let entries = try ZipReader(fileURL: zip).readEntries()
    XCTAssertEqual(entries.count, 1)
    let target = sandbox.root.appendingPathComponent("out")
    XCTAssertThrowsError(
      try ZipReader(fileURL: zip).extract(entries[0], to: target, password: nil, progress: { _ in })
    ) {
      guard case ArchiveReadError.truncated? = $0 as? ArchiveReadError else {
        return XCTFail("\($0)")
      }
    }
  }

  func testBoundedReaderClampsARangePastTheEnd() throws {
    let url = try sandbox.file("five.bin", bytes: 5)
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var reader = BoundedReader(handle: handle, offset: 2, length: UInt64.max)
    XCTAssertEqual(reader.remaining, UInt64.max - 2)
    XCTAssertEqual(try reader.next()?.count, 3, "reads what the file has")
    XCTAssertThrowsError(try reader.next(), "then reports the short range, never past the end")
  }
}
