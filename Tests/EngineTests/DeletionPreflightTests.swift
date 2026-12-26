import XCTest

/// Permanent deletion empties a folder before it removes it. When the
/// folder itself, or an entry deep inside, may not be removed, the deletion
/// used to stop there: the files before it were gone and the error said the
/// folder could not be deleted. Now nothing is deleted in that case.
final class DeletionPreflightTests: XCTestCase {
  var sandbox: Sandbox!
  let ops = FileOperations()
  private var fm: FileManager { FileManager.default }

  override func setUpWithError() throws { sandbox = try Sandbox() }

  override func tearDown() {
    // Whatever a test locked must open again, or the sandbox stays on disk.
    _ = try? runTool("/bin/chmod", ["-RN", sandbox.root.path])
    if let walk = fm.enumerator(atPath: sandbox.root.path) {
      for case let relative as String in walk {
        let path = sandbox.root.appendingPathComponent(relative).path
        chflags(path, 0)
        var status = stat()
        if lstat(path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR { chmod(path, 0o755) }
      }
    }
    sandbox.tearDown()
  }

  /// `name/a.txt` and `name/deep/b.txt` under `parent`.
  private func album(_ name: String = "Album", in parent: URL? = nil) throws -> URL {
    let album = try sandbox.dir(name, in: parent)
    try sandbox.file("a.txt", bytes: 3, in: album)
    try sandbox.file("b.txt", bytes: 3, in: try sandbox.dir("deep", in: album))
    return album
  }

  private func assertBlocked(
    _ urls: [URL], by name: String, _ reason: DeletionPreflight.Blocked.Reason,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try ops.deletePermanently(urls), file: file, line: line) { error in
      let blocked = error as? DeletionPreflight.Blocked
      XCTAssertEqual(blocked?.url.lastPathComponent, name, file: file, line: line)
      XCTAssertEqual(blocked?.reason, reason, file: file, line: line)
    }
  }

  func testAFolderInAFolderThatMayNotChangeKeepsEverythingInside() throws {
    let holder = try sandbox.dir("holder")
    let album = try album(in: holder)
    XCTAssertEqual(chmod(holder.path, 0o555), 0)

    assertBlocked([album], by: "Album", .noPermission)
    XCTAssertEqual(treeSnapshot(album), ["a.txt", "deep", "deep/b.txt"], "not hollowed out")
  }

  func testAFolderWithARuleAgainstDeletingItKeepsEverythingInside() throws {
    let album = try album()
    _ = try runTool("/bin/chmod", ["+a", "everyone deny delete", album.path])

    assertBlocked([album], by: "Album", .noPermission)
    XCTAssertEqual(treeSnapshot(album), ["a.txt", "deep", "deep/b.txt"])
  }

  func testALockedFileDeepInsideStopsTheDeletionBeforeItStarts() throws {
    let album = try album()
    let locked = album.appendingPathComponent("deep/b.txt")
    XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)

    assertBlocked([album], by: "b.txt", .locked)
    XCTAssertEqual(treeSnapshot(album), ["a.txt", "deep", "deep/b.txt"], "a.txt went first before")
    XCTAssertEqual(
      DeletionPreflight.Blocked(url: locked, reason: .locked).localizedDescription,
      "“\(NameDirection.isolated("b.txt"))” is locked.")
  }

  func testAReadOnlyFolderDeepInsideKeepsWhatIsBelowIt() throws {
    let album = try album()
    try sandbox.file("c.txt", bytes: 3, in: try sandbox.dir("deep/deeper", in: album))
    XCTAssertEqual(chmod(album.appendingPathComponent("deep").path, 0o555), 0)

    // Whichever entry of the read-only folder the walk meets first.
    XCTAssertThrowsError(try ops.deletePermanently([album])) { error in
      let blocked = error as? DeletionPreflight.Blocked
      XCTAssertEqual(blocked?.reason, .noPermission)
      XCTAssertEqual(blocked?.url.deletingLastPathComponent().lastPathComponent, "deep")
    }
    XCTAssertEqual(
      treeSnapshot(album), ["a.txt", "deep", "deep/b.txt", "deep/deeper", "deep/deeper/c.txt"])
  }

  func testAFolderThatCannotBeListedIsNotEmptiedAroundIt() throws {
    let album = try album()
    XCTAssertEqual(chmod(album.appendingPathComponent("deep").path, 0o000), 0)

    assertBlocked([album], by: "deep", .noPermission)
    XCTAssertTrue(sandbox.exists(album.appendingPathComponent("a.txt")))
  }

  func testOneBlockedItemKeepsTheOthersOfTheSelectionToo() throws {
    let free = try album("Free")
    let album = try album()
    XCTAssertEqual(chflags(album.appendingPathComponent("a.txt").path, UInt32(UF_IMMUTABLE)), 0)

    assertBlocked([free, album], by: "a.txt", .locked)
    XCTAssertEqual(
      treeSnapshot(free), ["a.txt", "deep", "deep/b.txt"], "listed first, still whole")
  }

  func testWhatMayGoStillGoes() throws {
    let album = try album()
    let readOnlyFile = try sandbox.file("read-only.txt", bytes: 3, in: album)
    XCTAssertEqual(chmod(readOnlyFile.path, 0o444), 0)  // the folder decides, not the file's mode
    try sandbox.dir("empty-read-only", in: album)
    XCTAssertEqual(chmod(album.appendingPathComponent("empty-read-only").path, 0o555), 0)
    // A link to a place that may not change is only a link.
    try fm.createSymbolicLink(
      atPath: album.appendingPathComponent("link").path, withDestinationPath: "/etc")
    let file = try sandbox.file("single.txt", bytes: 3)

    try ops.deletePermanently([album, file])
    XCTAssertFalse(sandbox.exists(album))
    XCTAssertFalse(sandbox.exists(file))
    XCTAssertTrue(fm.fileExists(atPath: "/etc"))
  }

  func testAnItemThatIsGoneAlreadyIsLeftToTheDeletionToReport() throws {
    let missing = sandbox.root.appendingPathComponent("missing")
    XCTAssertNoThrow(try DeletionPreflight.check([missing]))
    XCTAssertThrowsError(try ops.deletePermanently([missing])) { error in
      XCTAssertNil(error as? DeletionPreflight.Blocked)
    }
  }
}
