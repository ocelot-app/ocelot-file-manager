import XCTest

final class ArchiveServiceTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testZipCreatesArchiveWithKeepBothName() async throws {
    let folder = try sandbox.dir("Project")
    try sandbox.file("a.txt", bytes: 100, in: folder)
    try sandbox.file("b.txt", bytes: 100, in: folder)
    let first = try await ArchiveService().zip([folder], into: sandbox.root)
    XCTAssertEqual(first.lastPathComponent, "Project.zip")
    XCTAssertTrue(sandbox.exists(first))
    let size = try FileManager.default.attributesOfItem(atPath: first.path)[.size] as? Int ?? 0
    XCTAssertGreaterThan(size, 0)

    let second = try await ArchiveService().zip([folder], into: sandbox.root)
    XCTAssertEqual(second.lastPathComponent, "Project 2.zip")

    let a = try sandbox.file("x.txt", bytes: 1)
    let b = try sandbox.file("y.txt", bytes: 1)
    let multi = try await ArchiveService().zip([a, b], into: sandbox.root)
    XCTAssertEqual(multi.lastPathComponent, "Archive.zip")
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
        .contains(where: StagingLedger.isStagingName), "staging folder and output removed")
    let out2 = try sandbox.dir("out2")
    let p2 = Process()
    p2.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p2.arguments = ["-x", "-k", multi.path, out2.path]
    try p2.run()
    p2.waitUntilExit()
    XCTAssertTrue(
      sandbox.exists(out2.appendingPathComponent("x.txt"))
        && sandbox.exists(out2.appendingPathComponent("y.txt")),
      "multi-item archive holds the items at top level")

    // Round-trip through ditto -x proves the archive is a real zip with the folder kept.
    let out = try sandbox.dir("out")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-x", "-k", first.path, out.path]
    try p.run()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0)
    XCTAssertTrue(sandbox.exists(out.appendingPathComponent("Project/a.txt")))
  }

  func testZipOfMissingSourceThrowsAndLeavesNoFile() async throws {
    do {
      _ = try await ArchiveService().zip(
        [sandbox.root.appendingPathComponent("nope")], into: sandbox.root)
      XCTFail("expected failure")
    } catch {
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path), [],
        "neither the archive nor its staging file")
    }
  }

  /// A link under the archive's name, even one that leads nowhere, takes the
  /// name: the archive goes beside it, never through it.
  func testZipPassesOverANameHeldByADanglingLink() async throws {
    let folder = try sandbox.dir("Project")
    try sandbox.file("a.txt", bytes: 10, in: folder)
    let elsewhere = sandbox.root.appendingPathComponent("elsewhere.zip")
    let link = sandbox.root.appendingPathComponent("Project.zip")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
    let archive = try await ArchiveService().zip([folder], into: sandbox.root)
    XCTAssertEqual(archive.lastPathComponent, "Project 2.zip")
    XCTAssertFalse(sandbox.exists(elsewhere), "nothing was written through the link")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: link.path), elsewhere.path)
  }

  /// Two panes compressing the same folder at once both pick "Project.zip";
  /// the one that comes second takes the next name instead of failing and
  /// removing the other's archive.
  func testTwoCompressionsAtOnceEachKeepTheirArchive() async throws {
    let folder = try sandbox.dir("Project")
    for index in 0..<20 { try sandbox.file("f\(index).txt", bytes: 50_000, in: folder) }
    let out = try sandbox.dir("out")
    async let first = ArchiveService().zip([folder], into: out)
    async let second = ArchiveService().zip([folder], into: out)
    let names = Set(try await [first, second].map(\.lastPathComponent))
    XCTAssertEqual(names, ["Project.zip", "Project 2.zip"])
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: out.path)), names,
      "both whole, no staging left")
  }

  /// A cancelled compression leaves no truncated archive in the user's folder.
  func testACancelledZipLeavesNoArchiveBehind() async throws {
    let folder = try sandbox.dir("Photos")
    for index in 0..<50 { try sandbox.file("p\(index).raw", bytes: 200_000, in: folder) }
    let out = try sandbox.dir("out")
    let zipping = Task { try await ArchiveService().zip([folder], into: out) }
    zipping.cancel()
    do {
      _ = try await zipping.value
      XCTFail("cancelled")
    } catch is CancellationError {
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
  }
}
