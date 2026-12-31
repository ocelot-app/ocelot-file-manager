import XCTest

/// Compress of a file past 4 GB (a hole, so neither it nor the archive takes
/// room on the disk) and of more items than a 16-bit count holds.
final class ZipWideRecordsLoadTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testAFilePastFourGigabytesKeepsItsSize() async throws {
    let source = try sandbox.dir("movies")
    let big = try sandbox.file("a-big.mov", bytes: 0, in: source)
    try Data("after".utf8).write(to: source.appendingPathComponent("b.txt"))
    let size = ZipReader.wrapModulus + 1_000
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: size)
    try handle.close()

    let zip = try await ArchiveService().zip([source], into: sandbox.root)
    let entries = try ZipReader(fileURL: zip).readEntries()
    XCTAssertEqual(
      entries.first { $0.path == "movies/a-big.mov" }?.size, Int64(size))
    let listed = try runTool("/usr/bin/zipinfo", ["-l", zip.path])
    XCTAssertTrue(listed.contains(" \(size) "), listed)
    try runTool("/usr/bin/unzip", ["-t", "-qq", zip.path])
  }

  func testMoreEntriesThanTheCountHolds() async throws {
    let source = try sandbox.dir("many")
    let count = Int(ZipLayout.Field.wide16) + 10
    for index in 0..<count {
      let fd = open(source.appendingPathComponent("f\(index)").path, O_CREAT | O_WRONLY, 0o600)
      XCTAssertGreaterThanOrEqual(fd, 0)
      close(fd)
    }
    let zip = try await ArchiveService().zip([source], into: sandbox.root)
    // The archiver may add entries of attributes beside the files' own.
    let held = try ZipReader(fileURL: zip).readEntries().count
    XCTAssertGreaterThan(held, count)
    let listed = try runTool("/usr/bin/zipinfo", ["-h", zip.path])
    XCTAssertTrue(listed.contains("number of entries: \(held)"), listed)
  }
}
