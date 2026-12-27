import XCTest

/// gzip and xz files as writers other than `tar` leave them: several
/// streams joined, padding, damage at the end.
final class CompressedStreamTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private let first = Data.random(150_000, seed: 1)
  private let second = Data.text("the second stream")

  /// One stream of each format, as the system's tools write it.
  private func packed(_ data: Data, _ container: CompressedStream.Container) throws -> Data {
    let plain = sandbox.root.appendingPathComponent("plain-\(UUID().uuidString)")
    try data.write(to: plain)
    switch container {
    case .gzip:
      try runTool("/usr/bin/gzip", [plain.path])
      return try Data(contentsOf: plain.appendingPathExtension("gz"))
    case .xz:
      let archive = plain.appendingPathExtension("xz")
      // The tool writes xz only as an archive's filter: "raw" is the file alone.
      try runTool(
        "/usr/bin/tar",
        [
          "-c", "--format=raw", "--xz", "-f", archive.path, "-C", sandbox.root.path,
          plain.lastPathComponent,
        ])
      return try Data(contentsOf: archive)
    }
  }

  private func content(_ file: Data, _ container: CompressedStream.Container, strict: Bool) throws
    -> Data
  {
    let url = sandbox.root.appendingPathComponent("packed-\(UUID().uuidString)")
    try file.write(to: url)
    let stream = try CompressedStream(url: url, container: container, strict: strict)
    var content = Data()
    while let piece = try stream.next() { content += piece }
    return content
  }

  func testJoinedStreamsAreOneContent() throws {
    for container in [CompressedStream.Container.gzip, .xz] {
      let one = try packed(first, container)
      let two = try packed(second, container)
      let empty = try packed(Data(), container)
      for strict in [true, false] {
        XCTAssertEqual(try content(one, container, strict: strict), first)
        XCTAssertEqual(try content(empty, container, strict: strict), Data())
        XCTAssertEqual(
          try content(one + two + one, container, strict: strict), first + second + first)
        XCTAssertEqual(try content(two + empty + two, container, strict: strict), second + second)
        // Padded with zeros, as tapes and some writers do.
        XCTAssertEqual(
          try content(one + Data(count: 100_000), container, strict: strict), first)
      }
    }
  }

  /// Streams that end anywhere around the edge of a read from the file.
  func testAStreamThatEndsAtTheEdgeOfARead() throws {
    let two = try packed(second, .gzip)
    let noise = Data.random(CompressedStream.chunk, seed: 3)
    let extra = try packed(noise, .gzip).count - CompressedStream.chunk
    for size in (CompressedStream.chunk - extra - 10)...(CompressedStream.chunk - extra + 10) {
      let one = noise.prefix(size)
      let file = try packed(Data(one), .gzip) + two
      XCTAssertEqual(try content(file, .gzip, strict: true), one + second, "\(size) bytes")
    }
  }

  /// The checksum and size of a stream, written inside its own data with
  /// another stream after them: only a search for the end would stop there
  /// and show what other tools do not.
  func testAStreamHiddenBehindAFalseEndIsNotRead() throws {
    let hidden = try packed(Data.text("hidden from other tools"), .gzip)
    let shown = try contentThatHoldsItsOwnTrailer(followedBy: hidden)
    let file = stored(shown)
    XCTAssertNotNil(file.range(of: ownTrailer(shown) + hidden), "the false end is in the file")
    for strict in [true, false] {
      XCTAssertEqual(try content(file, .gzip, strict: strict), shown)
    }
  }

  /// A gzip file that holds `content` as it is: one stored block, up to 64 KB.
  private func stored(_ content: Data) -> Data {
    let size = UInt16(content.count)
    let header = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3])
    let lengths = [size, ~size].flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    return header + [1] + lengths + content + ownTrailer(content)
  }

  private func ownTrailer(_ content: Data) -> Data {
    littleEndian(CRC32.checksum(content)) + littleEndian(UInt32(content.count))
  }

  private func littleEndian(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
  }

  /// A CRC-32 is linear in the bytes it covers: the four bytes that make it
  /// name itself come out of 32 equations, one for each of its bits.
  private func contentThatHoldsItsOwnTrailer(followedBy hidden: Data) throws -> Data {
    let noise = Data.random(4_000, seed: 5)
    let size = noise.count + 8 + hidden.count + noise.count
    func content(_ sum: UInt32) -> Data {
      noise + littleEndian(sum) + littleEndian(UInt32(size)) + hidden + noise
    }
    func sum(_ guess: UInt32) -> UInt32 { CRC32.checksum(content(guess)) }

    let base = sum(0)
    let effects = (0..<32).map { sum(1 << $0) ^ base }
    // Row `bit`: which bits of the sum change it (low half) and what is asked (bit 32).
    var rows: [UInt64] = (0..<32).map { bit in
      var row = UInt64(base >> bit & 1) << 32
      for (column, effect) in effects.enumerated() { row |= UInt64(effect >> bit & 1) << column }
      return row ^ (1 << bit)
    }
    for column in 0..<32 {
      let pivot = try XCTUnwrap(rows[column...].firstIndex { $0 >> column & 1 == 1 })
      rows.swapAt(column, pivot)
      for other in rows.indices where other != column && rows[other] >> column & 1 == 1 {
        rows[other] ^= rows[column]
      }
    }
    let answer = rows.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element >> 32) << $1.offset }
    XCTAssertEqual(sum(answer), answer)
    return content(answer)
  }

  func testDataAfterTheLastStream() throws {
    for container in [CompressedStream.Container.gzip, .xz] {
      let file = try packed(second, container) + Data("something else".utf8)
      XCTAssertEqual(try content(file, container, strict: false), second)
      XCTAssertThrowsError(try content(file, container, strict: true))
    }
  }

  func testDamageIsFoundByAStrictReader() throws {
    let gzip = try packed(second, .gzip)
    var wrongSum = gzip
    wrongSum[wrongSum.count - 6] ^= 0xFF
    XCTAssertThrowsError(try content(wrongSum, .gzip, strict: true))
    XCTAssertEqual(try content(wrongSum, .gzip, strict: false), second)
    XCTAssertThrowsError(try content(gzip.dropLast(3), .gzip, strict: true))
    XCTAssertEqual(try content(gzip.dropLast(3), .gzip, strict: false), second)
    // The checksum of the first stream lost, with a whole stream behind it.
    let lostSum = gzip.dropLast(8) + gzip + gzip.suffix(8)
    XCTAssertThrowsError(try content(lostSum, .gzip, strict: true))
    // Cut inside the data: nobody takes that for the whole.
    for container in [CompressedStream.Container.gzip, .xz] {
      let file = try packed(first, container)
      XCTAssertThrowsError(try content(file.prefix(file.count / 2), container, strict: true))
      XCTAssertThrowsError(try content(file.prefix(file.count / 2), container, strict: false))
    }
    XCTAssertThrowsError(try content(Data(), .gzip, strict: false))
    XCTAssertThrowsError(try content(Data("no archive".utf8), .xz, strict: false))
  }
}
