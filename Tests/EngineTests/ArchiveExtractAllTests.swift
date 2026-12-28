import XCTest

/// Extract to Here writes the archive straight into its new folder, on the
/// folder's own disk, and a failed run leaves that folder empty. Quick Look
/// and Open, which extract into the temporary folder, refuse what would not
/// fit there before writing anything.
final class ArchiveExtractAllTests: XCTestCase {
  var sandbox: Sandbox!
  var tree: URL!
  override func setUpWithError() throws {
    sandbox = try Sandbox()
    tree = try sandbox.dir("tree")
    try Data("top".utf8).write(to: tree.appendingPathComponent("a.txt"))
    let nested = try sandbox.dir("inner/deeper", in: tree)
    try Data("nested".utf8).write(to: nested.appendingPathComponent("b.txt"))
    try sandbox.dir("empty", in: tree)
  }
  override func tearDown() { sandbox.tearDown() }

  private var cache: URL { sandbox.root.appendingPathComponent("cache") }

  private func archive(_ name: String, format: String) throws -> URL {
    let url = sandbox.root.appendingPathComponent(name)
    try runTool("/usr/bin/tar", ["--format", format, "-cf", url.path, "-C", tree.path, "."])
    return url
  }

  private func names(in folder: URL) throws -> [String] {
    let walker = FileManager.default.enumerator(atPath: folder.path)
    return ((walker?.allObjects as? [String]) ?? []).sorted()
  }

  /// A file `docs` beside a folder `Docs`: refused whole, in either order,
  /// and never extracted with the folder's files gone.
  func testAFileNamedAsAFolderOfTheArchiveIsRefusedAndNothingIsLeft() throws {
    let guide = (
      name: "Docs/guide.txt", data: Data("guide".utf8), declaredSize: UInt32?.none,
      crc: UInt32?.none
    )
    let file = (
      name: "docs", data: Data("a file".utf8), declaredSize: UInt32?.none, crc: UInt32?.none
    )
    for (name, entries) in [
      ("folder-first.zip", [guide, file]), ("file-first.zip", [file, guide]),
    ] {
      let opened = try ArchiveIndexCache(capacity: 1).open(
        try sandbox.craftZip(name, entries: entries))
      let folder = try sandbox.dir("out-\(name)")
      XCTAssertThrowsError(
        try ArchiveMaterializer(root: cache).extractAll(from: opened, into: folder, password: nil),
        name
      ) { error in
        guard case ArchiveReadError.unsupportedEntry(let message) = error else {
          return XCTFail("\(error)")
        }
        XCTAssertTrue(message.contains("docs") && message.contains("Docs"), message)
        XCTAssertFalse(message.hasSuffix("."), "the sentence around it ends with the full stop")
      }
      XCTAssertEqual(try names(in: folder), [], name)
    }
  }

  /// The writer of one file never removes a folder that stands at its path.
  func testAFileIsNeverWrittenInPlaceOfAFolder() throws {
    let folder = try sandbox.dir("Docs")
    let kept = folder.appendingPathComponent("guide.txt")
    try Data("guide".utf8).write(to: kept)
    XCTAssertThrowsError(try ExtractionSink(destination: folder, declaredSize: 1))
    XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "guide")
    let stale = sandbox.root.appendingPathComponent("stale.txt")
    try Data("old".utf8).write(to: stale)
    var sink = try ExtractionSink(destination: stale, declaredSize: 3)
    try sink.write(Data("new".utf8))
    try sink.closeCheckingSize()
    XCTAssertEqual(try String(contentsOf: stale, encoding: .utf8), "new", "a file is written anew")
  }

  /// 7z goes through the system tool, zip through Ocelot's own reader:
  /// either way only the archive's items are left.
  func testEveryItemLandsInTheFolderAndNothingElse() throws {
    for archive in [try archive("a.7z", format: "7zip"), try archive("a.zip", format: "zip")] {
      let opened = try ArchiveIndexCache(capacity: 1).open(archive)
      let folder = try sandbox.dir("out-\(archive.pathExtension)")
      try ArchiveMaterializer(root: cache).extractAll(from: opened, into: folder, password: nil)
      XCTAssertEqual(
        try names(in: folder),
        ["a.txt", "empty", "inner", "inner/deeper", "inner/deeper/b.txt"], archive.lastPathComponent
      )
      XCTAssertEqual(
        try String(
          contentsOf: folder.appendingPathComponent("inner/deeper/b.txt"), encoding: .utf8),
        "nested")
      XCTAssertFalse(sandbox.exists(cache), "nothing staged in the temporary folder")
    }
  }

  /// The tool writes straight into the new folder, so a run cut short at any
  /// point, a crash included, leaves no hidden folder among the items.
  func testTheToolWritesIntoTheFolderWithNoHiddenStaging() throws {
    let opened = try ArchiveIndexCache(capacity: 1).open(try archive("a.7z", format: "7zip"))
    let folder = try sandbox.dir("out")
    var seenMidway: [[String]] = []
    try ArchiveMaterializer(root: cache).extractAll(
      from: opened, into: folder, password: nil,
      progress: { done, _ in
        if done > 0 { seenMidway.append((try? self.names(in: folder)) ?? []) }
      })
    XCTAssertFalse(seenMidway.isEmpty)
    for names in seenMidway {
      XCTAssertFalse(names.contains { $0.hasPrefix(".") }, "\(names)")
    }
  }

  func testAFailedExtractionLeavesTheFolderEmpty() throws {
    let zip = sandbox.root.appendingPathComponent("stored.zip")
    try Data("SECOND-ENTRY-BYTES".utf8).write(to: tree.appendingPathComponent("second.txt"))
    try runTool("/usr/bin/zip", ["-q", "-0", "-r", zip.path, "."], cwd: tree)
    var bytes = try Data(contentsOf: zip)
    let spoiled = try XCTUnwrap(bytes.range(of: Data("SECOND-ENTRY-BYTES".utf8)))
    bytes.replaceSubrange(spoiled, with: Data("XXXXXXXXXXXXXXXXXX".utf8))
    try bytes.write(to: zip)
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)

    let folder = try sandbox.dir("out")
    XCTAssertThrowsError(
      try ArchiveMaterializer(root: cache).extractAll(from: opened, into: folder, password: nil)
    ) { error in
      guard case .integrity? = error as? ArchiveReadError else { return XCTFail("\(error)") }
    }
    XCTAssertEqual(try names(in: folder), [], "the items written before the bad one are gone")
  }

  func testATemporaryExtractionThatWouldNotFitIsRefusedBeforeWriting() throws {
    let archive = try archive("a.zip", format: "zip")
    let opened = try ArchiveIndexCache(capacity: 1).open(archive)
    let entry = try XCTUnwrap(opened.index.entry(at: "a.txt"))
    let full = VolumeSpace(available: { _ in 1 }, clones: { _ in false })
    let materializer = ArchiveMaterializer(root: cache, space: full)
    XCTAssertThrowsError(try materializer.materialize([entry], from: opened, password: nil)) {
      error in
      XCTAssertNotNil(error as? SpaceShortfall, "\(error)")
    }
    XCTAssertFalse(sandbox.exists(materializer.localURL(for: entry, in: opened)))
  }
}
