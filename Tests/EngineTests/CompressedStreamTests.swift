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
