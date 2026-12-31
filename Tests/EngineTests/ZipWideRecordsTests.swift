import XCTest

/// The ZIP64 records given to an archive of the system's archiver. The limit
/// is lowered, so a small archive takes every path a big one takes.
final class ZipWideRecordsTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func folder() throws -> URL {
    let folder = try sandbox.dir("Проект")
    try Data(repeating: 7, count: 5_000).write(to: folder.appendingPathComponent("big.txt"))
    try sandbox.file("empty.txt", bytes: 0, in: folder)
    let inner = try sandbox.dir("inner", in: folder)
    try Data("small".utf8).write(to: inner.appendingPathComponent("last.txt"))
    return folder
  }

  /// As Compress does it, without the step under test.
  private func pack(_ folder: URL, to zip: URL) throws {
    try runTool(
      "/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, zip.path])
  }

  func testEveryProgramReadsAnArchiveWithWideRecords() throws {
    let source = try folder()
    for limit: UInt64 in [1, 100, 4_000] {
      let zip = sandbox.root.appendingPathComponent("wide-\(limit).zip")
      try pack(source, to: zip)
      let before = try ZipReader(fileURL: zip).readEntries()
      let wide = ZipWideRecords(wideFrom: limit)
      try wide.add(to: zip, survey: try wide.survey([source]))

      let after = try ZipReader(fileURL: zip).readEntries()
      XCTAssertEqual(after.map(\.path), before.map(\.path), "\(limit)")
      XCTAssertEqual(after.map(\.size), before.map(\.size), "\(limit)")
      let handle = try FileHandle(forReadingFrom: zip)
      defer { try? handle.close() }
      let layout = try ZipLayout.read(handle, fileSize: try ZipReader(fileURL: zip).fileSize)
      XCTAssertEqual(layout.records.map(\.size), before.map { UInt64($0.size) }, "\(limit)")
      // Only a size is wide with the last limit, and that needs no wide end record.
      XCTAssertEqual(layout.wideEnd != nil, limit < 4_000, "\(limit)")
      try runTool("/usr/bin/unzip", ["-t", "-qq", zip.path])
      let out = try sandbox.dir("out-\(limit)")
      try runTool("/usr/bin/tar", ["-xf", zip.path, "-C", out.path])
      XCTAssertEqual(
        try Data(contentsOf: out.appendingPathComponent("Проект/big.txt")).count, 5_000)
      let copy = try sandbox.dir("copy-\(limit)")
      try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, copy.path])
      XCTAssertEqual(
        try String(
          contentsOf: copy.appendingPathComponent("Проект/inner/last.txt"), encoding: .utf8),
        "small")
    }
  }

  func testASmallArchiveIsLeftAsItIs() throws {
    let source = try folder()
    let zip = sandbox.root.appendingPathComponent("small.zip")
    try pack(source, to: zip)
    let bytes = try Data(contentsOf: zip)
    let wide = ZipWideRecords()
    try wide.add(to: zip, survey: try wide.survey([source]))
    XCTAssertEqual(try Data(contentsOf: zip), bytes)
  }

  /// A deflated entry's size past 32 bits is only in the file it came from.
  func testTheSurveyNamesBigFilesByTheirPathInTheArchive() throws {
    let source = try folder()
    try FileManager.default.createSymbolicLink(
      at: source.appendingPathComponent("link"),
      withDestinationURL: source.appendingPathComponent("big.txt"))
    let survey = try ZipWideRecords(wideFrom: 1_000).survey([source])
    XCTAssertEqual(survey.bigFiles, ["Проект/big.txt": 5_000], "a link is not followed")
    XCTAssertEqual(survey.itemCount, 6)
  }
}
