import XCTest

/// Extracted entries are reused while they are as extracted; a file an app
/// saved after it was opened from the archive is neither handed out as the
/// archive's content nor overwritten.
final class ArchiveMaterializerTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private var out: URL { sandbox.root.appendingPathComponent("out") }

  /// notes.txt and second.txt stored (not deflated), so their bytes can be found and spoiled.
  private func zip() throws -> URL {
    let source = try sandbox.dir("source")
    try Data("archive text".utf8).write(to: source.appendingPathComponent("notes.txt"))
    try Data("SECOND-ENTRY-BYTES".utf8).write(to: source.appendingPathComponent("second.txt"))
    let zip = sandbox.root.appendingPathComponent("a.zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", "-0", zip.path, "notes.txt", "second.txt"]
    process.currentDirectoryURL = source
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return zip
  }

  private func extract(
    _ name: String, from zip: URL, kept: inout [URL]
  ) throws -> URL {
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let entry = try XCTUnwrap(opened.index.entry(at: name))
    var heard: [URL] = []
    let local = try ArchiveMaterializer(root: out).materialize(
      [entry], from: opened, password: nil, keptEdit: { heard.append($0) })[0]
    kept += heard
    return local
  }

  private func inode(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
  }

  /// Another archive at the same path: the old listing's offsets lead to
  /// other bytes there, so nothing is taken out by them.
  func testAnArchiveReplacedAfterItWasListedIsNotRead() throws {
    let zip = try zip()
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let entry = try XCTUnwrap(opened.index.entry(at: "notes.txt"))
    try (Data(count: 10) + Data(contentsOf: zip)).write(to: zip, options: .atomic)
    let materializer = ArchiveMaterializer(root: out)
    XCTAssertThrowsError(try materializer.materialize([entry], from: opened, password: nil)) {
      XCTAssertEqual($0 as? ArchiveUpdateError, .archiveChangedMeanwhile)
    }
    let folder = try sandbox.dir("all")
    XCTAssertThrowsError(try materializer.extractAll(from: opened, into: folder, password: nil)) {
      XCTAssertEqual($0 as? ArchiveUpdateError, .archiveChangedMeanwhile)
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
  }

  func testAnExtractedFileHasItsEntrysDateAndIsReused() throws {
    let zip = try zip()
    var kept: [URL] = []
    let first = try extract("notes.txt", from: zip, kept: &kept)
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let entry = try XCTUnwrap(opened.index.entry(at: "notes.txt"))
    XCTAssertEqual(ArchiveMaterializer.state(of: first, for: entry), .asExtracted)
    let date = try FileManager.default.attributesOfItem(atPath: first.path)[.modificationDate]
    XCTAssertEqual(
      try XCTUnwrap(date as? Date).timeIntervalSince1970,
      try XCTUnwrap(entry.modified).timeIntervalSince1970, accuracy: 0.000_001)

    let before = try inode(first)
    let again = try extract("notes.txt", from: zip, kept: &kept)
    XCTAssertEqual(try inode(again), before, "not extracted twice")
    XCTAssertEqual(kept, [])
  }

  /// The same size after the edit: a check by size alone took the edit for
  /// the archive's content and handed it to Copy and Extract.
  func testAFileEditedInPlaceIsKeptAndTheArchivesContentComesBack() throws {
    let zip = try zip()
    var kept: [URL] = []
    let local = try extract("notes.txt", from: zip, kept: &kept)
    try Data("edited text!".utf8).write(to: local)  // as many bytes as before

    let fresh = try extract("notes.txt", from: zip, kept: &kept)
    XCTAssertEqual(try String(contentsOf: fresh, encoding: .utf8), "archive text")
    XCTAssertEqual(kept.count, 1)
    let edit = try XCTUnwrap(kept.first)
    XCTAssertEqual(try String(contentsOf: edit, encoding: .utf8), "edited text!")
    XCTAssertTrue(
      FSIdentity.path(edit.path, isInside: ArchiveMaterializer(root: out).edited.path),
      "outside the extraction folder, so Extract Here never takes it along")
  }

  /// An atomic save puts a new file in place; a second edit later is kept
  /// beside the first, never over it.
  func testEditsAreNeverOverwrittenNeitherByExtractionNorByEachOther() throws {
    let zip = try zip()
    var kept: [URL] = []
    for round in 1...2 {
      let local = try extract("notes.txt", from: zip, kept: &kept)
      try Data("save \(round), longer than before".utf8).write(to: local, options: .atomic)
    }
    _ = try extract("notes.txt", from: zip, kept: &kept)
    XCTAssertEqual(
      try kept.map { try String(contentsOf: $0, encoding: .utf8) },
      ["save 1, longer than before", "save 2, longer than before"])
    XCTAssertEqual(
      Set(kept.map(\.lastPathComponent)), ["notes.txt", "notes 2.txt"])
  }

  /// An archive may claim any date: one no disk can store must neither
  /// crash the stamp nor leave the file unfindable (and set aside each time).
  func testADateNoDiskCanStoreCountsAsUndated() {
    for seconds in [1e300, -1e300, 1e12] {
      let entry = ArchiveEntry(
        path: "x.txt", isDirectory: false, size: 1,
        modified: Date(timeIntervalSince1970: seconds), locator: .tar(dataOffset: 0))
      let stamp = ArchiveMaterializer.stampTime(for: entry)
      let undated = ArchiveMaterializer.stampTime(
        for: ArchiveEntry(
          path: "x.txt", isDirectory: false, size: 1, modified: nil, locator: .tar(dataOffset: 0)))
      XCTAssertEqual(stamp.tv_sec, undated.tv_sec, "\(seconds)")
    }
  }

  /// The app died after writing a file and before stamping it: the next run
  /// sees the run's note, removes what it was writing and extracts it again,
  /// instead of keeping the cut-short file as an edit.
  func testAFileARunDidNotLiveToStampIsNotTakenForAnEdit() throws {
    let zip = try zip()
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let entry = try XCTUnwrap(opened.index.entry(at: "notes.txt"))
    let materializer = ArchiveMaterializer(root: out)
    let local = materializer.localURL(for: entry, in: opened)
    try FileManager.default.createDirectory(
      at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("archive".utf8).write(to: local)  // cut short, never stamped
    let folderName = materializer.folder(for: opened).lastPathComponent
    try Data("notes.txt\n../../escape.txt".utf8).write(
      to: out.appendingPathComponent(folderName + ".run"))
    let escape = try sandbox.file("escape.txt", bytes: 1)

    var kept: [URL] = []
    let fresh = try extract("notes.txt", from: zip, kept: &kept)
    XCTAssertEqual(try String(contentsOf: fresh, encoding: .utf8), "archive text")
    XCTAssertEqual(kept, [], "no false 'was changed' alert")
    XCTAssertTrue(FSIdentity.exists(escape), "a path out of the folder is never touched")
  }

  /// A run that fails part-way leaves none of its files: one cut short has
  /// the right name, and a later run would take it for an app's edit.
  func testAFailedRunLeavesNothingThatLooksLikeAnEdit() throws {
    let zip = try zip()
    var bytes = try Data(contentsOf: zip)
    let marker = Data("SECOND-ENTRY-BYTES".utf8)
    let range = try XCTUnwrap(bytes.range(of: marker))
    bytes[range.lowerBound] = UInt8(ascii: "X")  // the stored CRC no longer matches
    try bytes.write(to: zip)

    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let entries = opened.index.entries.filter { !$0.isDirectory }
    let materializer = ArchiveMaterializer(root: out)
    XCTAssertThrowsError(try materializer.materialize(entries, from: opened, password: nil))
    for entry in entries {
      let local = materializer.localURL(for: entry, in: opened)
      XCTAssertEqual(ArchiveMaterializer.state(of: local, for: entry), .absent, entry.path)
    }
  }

  // MARK: Launch cleanup

  /// Past the day an untouched extraction is kept.
  private let twoDaysOn = Date(timeIntervalSinceNow: 2 * 24 * 60 * 60)

  /// Relative paths of the files in the test's Trash, with their text.
  private func trashedFiles() -> [String: String] {
    var found: [String: String] = [:]
    let walk = FileManager.default.enumerator(at: sandbox.trash, includingPropertiesForKeys: nil)
    while let url = walk?.nextObject() as? URL {
      guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
      found[url.lastPathComponent] = text
    }
    return found
  }

  private func leftInOut() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted()
  }

  func testThePurgeDeletesAnExtractionNobodyChanged() throws {
    let zip = try zip()
    var kept: [URL] = []
    _ = try extract("notes.txt", from: zip, kept: &kept)
    _ = try extract("second.txt", from: zip, kept: &kept)

    ArchiveMaterializer(root: out).purge()
    XCTAssertEqual(leftInOut().count, 2, "a fresh extraction and its list stay")

    ArchiveMaterializer(root: out).purge(now: twoDaysOn)
    XCTAssertEqual(leftInOut(), [], "the folder and its list are gone")
    XCTAssertEqual(trashedFiles(), [:], "nothing there was anyone's work")
  }

  /// A file opened from the archive and saved exists nowhere else: the
  /// cleanup leaves it, and never puts it in the Trash.
  func testThePurgeLeavesAFileSavedInPlace() throws {
    let zip = try zip()
    var kept: [URL] = []
    let local = try extract("notes.txt", from: zip, kept: &kept)
    let unchanged = try extract("second.txt", from: zip, kept: &kept)
    try Data("edited text!".utf8).write(to: local)  // as many bytes as before

    for _ in 1...2 { ArchiveMaterializer(root: out).purge(now: twoDaysOn) }
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "edited text!")
    XCTAssertFalse(sandbox.exists(unchanged), "the unchanged entry is deleted")
    XCTAssertEqual(trashedFiles(), [:])
  }

  func testThePurgeLeavesAnAtomicSaveAndAFileAddedBesideIt() throws {
    let zip = try zip()
    var kept: [URL] = []
    let local = try extract("notes.txt", from: zip, kept: &kept)
    let fresh = local.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try Data("saved as a new file".utf8).write(to: fresh)
    _ = try FileManager.default.replaceItemAt(local, withItemAt: fresh)
    let export = local.deletingLastPathComponent().appendingPathComponent("notes.pdf")
    try Data("pdf".utf8).write(to: export)

    ArchiveMaterializer(root: out).purge(now: twoDaysOn)
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "saved as a new file")
    XCTAssertEqual(try String(contentsOf: export, encoding: .utf8), "pdf")
    XCTAssertEqual(trashedFiles(), [:])
  }

  func testThePurgeLeavesEditsSetAside() throws {
    let zip = try zip()
    var kept: [URL] = []
    let local = try extract("notes.txt", from: zip, kept: &kept)
    try Data("my edit".utf8).write(to: local)
    _ = try extract("notes.txt", from: zip, kept: &kept)
    let aside = try XCTUnwrap(kept.first)

    ArchiveMaterializer(root: out).purge(now: twoDaysOn)
    XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "my edit")
    XCTAssertFalse(sandbox.exists(local), "the fresh copy nobody changed is deleted")
    XCTAssertEqual(trashedFiles(), [:])
  }

  /// A folder an older version filled has no list: nothing says which of
  /// its files were changed, so none is deleted.
  func testThePurgeLeavesAFolderWithoutAList() throws {
    let folder = try sandbox.dir("0123abcd", in: try sandbox.dir("out"))
    let file = folder.appendingPathComponent("a.txt")
    try Data("who knows".utf8).write(to: file)

    ArchiveMaterializer(root: out).purge(now: twoDaysOn)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "who knows")
    XCTAssertEqual(trashedFiles(), [:])
  }
}
