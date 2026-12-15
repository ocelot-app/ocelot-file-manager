import XCTest

/// What extracted files carry over from their archive: the quarantine mark of
/// a download, on every backend, and the execute bit the archive records.
final class ArchiveMaterializerOriginTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private var out: URL { sandbox.root.appendingPathComponent("out") }

  /// `tools/run.sh` (executable) and `tools/notes.txt`, packed by the
  /// system's own tool: `zip`, or `tar` with `options` (`-cf`, `-cjf`).
  private func archive(_ name: String, tool: String, _ options: [String]) throws -> URL {
    let source = try sandbox.dir("source-\(name)")
    let tools = try sandbox.dir("tools", in: source)
    let script = tools.appendingPathComponent("run.sh")
    try Data("#!/bin/sh\necho hi\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    try Data("notes".utf8).write(to: tools.appendingPathComponent("notes.txt"))
    let archive = sandbox.root.appendingPathComponent(name)
    // Without Mac metadata: `tar` would add `._` entries for extended attributes.
    let arguments =
      tool == "/usr/bin/zip"
      ? ["-q", "-r", archive.path, "tools"]
      : options + [archive.path, "--no-mac-metadata", "tools"]
    try runTool(tool, arguments, cwd: source)
    return archive
  }

  private func zip() throws -> URL { try archive("a.zip", tool: "/usr/bin/zip", []) }
  /// Read by TarReader.
  private func tar() throws -> URL { try archive("a.tar", tool: "/usr/bin/tar", ["-cf"]) }
  /// Read through the system's `tar` (ProcessArchiveReader).
  private func tarBzip2() throws -> URL {
    try archive("a.tar.bz2", tool: "/usr/bin/tar", ["-cjf"])
  }

  /// Extracts `paths` of `archive`; returns the local URL of each.
  private func extract(_ paths: [String], from archive: URL) throws -> [URL] {
    let opened = try ArchiveIndexCache(capacity: 1).open(archive)
    let entries = try paths.map { try XCTUnwrap(opened.index.entry(at: $0), $0) }
    return try ArchiveMaterializer(root: out).materialize(entries, from: opened, password: nil)
  }

  private func mark(_ archive: URL) throws {
    try QuarantineMark.put(["LSQuarantineAgentName": "OcelotTests"], on: archive)
  }

  private func isMarked(_ url: URL) throws -> Bool {
    try QuarantineMark.properties(of: url) != nil
  }

  private func mode(_ url: URL) throws -> Int {
    try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
  }

  // MARK: Quarantine

  func testEverythingTakenFromAMarkedArchiveCarriesItsMark() throws {
    for archive in [try zip(), try tar(), try tarBzip2()] {
      try mark(archive)
      let folder = try XCTUnwrap(try extract(["tools"], from: archive).first)
      for item in [
        folder, folder.appendingPathComponent("run.sh"),
        folder.appendingPathComponent("notes.txt"),
      ] {
        XCTAssertTrue(
          try isMarked(item), "\(archive.lastPathComponent): \(item.lastPathComponent)")
      }
    }
  }

  /// One file asked for: its folder in the extraction folder is marked too,
  /// since an app is a folder and Gatekeeper reads the mark on the app.
  func testTheFoldersAboveAnExtractedFileAreMarked() throws {
    let zip = try zip()
    try mark(zip)
    let file = try XCTUnwrap(try extract(["tools/notes.txt"], from: zip).first)
    XCTAssertTrue(try isMarked(file))
    XCTAssertTrue(try isMarked(file.deletingLastPathComponent()))
  }

  func testAnArchiveWithoutTheMarkLeavesItsFilesUnmarked() throws {
    let file = try XCTUnwrap(try extract(["tools/run.sh"], from: try zip()).first)
    XCTAssertFalse(try isMarked(file))
  }

  func testEachPathAndTheFoldersAboveItAreMarkedOnce() {
    func entry(_ path: String) -> ArchiveEntry {
      ArchiveEntry(
        path: path, isDirectory: false, size: 0, modified: nil, locator: .tar(dataOffset: 0))
    }
    let paths = ArchiveMaterializer.pathsToMark([
      entry("a/b/c.txt"), entry("a/b/d.txt"), entry("e"),
    ])
    XCTAssertEqual(paths, ["a", "a/b", "a/b/c.txt", "a/b/d.txt", "e"])
  }

  // MARK: Execute bit

  func testAnEntryTheArchiveMarksExecutableComesOutExecutable() throws {
    for archive in [try zip(), try tar()] {
      let files = try extract(["tools/run.sh", "tools/notes.txt"], from: archive)
      XCTAssertEqual(try mode(files[0]), 0o755, archive.lastPathComponent)
      XCTAssertEqual(try mode(files[1]) & 0o111, 0, "\(archive.lastPathComponent): not a program")
    }
  }

  func testTarHeadersReportTheExecuteBit() throws {
    let entries = try TarReader(fileURL: try tar()).readEntries()
    let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
    XCTAssertEqual(byName["run.sh"]?.isExecutable, true)
    XCTAssertEqual(byName["notes.txt"]?.isExecutable, false)
    XCTAssertEqual(byName["tools"]?.isExecutable, false, "a folder is never a program")
  }
}
