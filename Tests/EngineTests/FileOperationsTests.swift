import XCTest

/// Trash tests move files into the sandbox's own Trash folder (`Sandbox.trash`),
/// never the user's.
final class FileOperationsTests: XCTestCase {
  var sandbox: Sandbox!
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testRenameBasicAndNoOp() throws {
    let a = try sandbox.file("a.txt", bytes: 3)
    XCTAssertEqual(try ops.rename(a, to: "a.txt"), a.standardizedFileURL)
    let b = try ops.rename(a, to: "b.txt")
    XCTAssertEqual(b.lastPathComponent, "b.txt")
    XCTAssertFalse(sandbox.exists(a))
    XCTAssertTrue(sandbox.exists(b))
  }

  func testRemoveEmptyFolderNeverTakesContent() throws {
    let empty = try sandbox.dir("empty")
    try Data("view".utf8).write(to: empty.appendingPathComponent(".DS_Store"))
    XCTAssertTrue(FileOperations.removeEmptyFolder(empty))
    XCTAssertFalse(sandbox.exists(empty))
    // One hidden file is content, and then the system's own file stays too.
    let used = try sandbox.dir("used")
    for name in [".DS_Store", ".gitignore"] {
      try Data("x".utf8).write(to: used.appendingPathComponent(name))
    }
    XCTAssertFalse(FileOperations.removeEmptyFolder(used))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: used.path).count, 2)
    // A link to an empty folder is not that folder.
    let target = try sandbox.dir("target")
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    XCTAssertFalse(FileOperations.removeEmptyFolder(link))
    XCTAssertTrue(sandbox.exists(link) && sandbox.exists(target))
  }

  func testRenameRefusesExistingDestination() throws {
    let a = try sandbox.file("a.txt")
    let b = try sandbox.file("b.txt")
    XCTAssertThrowsError(try ops.rename(a, to: "b.txt")) { error in
      XCTAssertEqual(error as? FileOperationError, .destinationExists(b))
    }
    XCTAssertTrue(sandbox.exists(a), "failed rename must not touch the source")
  }

  func testCaseOnlyRenameSucceeds() throws {
    guard try sandbox.isCaseInsensitive() else { throw XCTSkip("case-sensitive volume") }
    let lower = try sandbox.file("readme.md", bytes: 2)
    let upper = try ops.rename(lower, to: "README.md")
    XCTAssertEqual(upper.lastPathComponent, "README.md")
    let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
    XCTAssertEqual(names, ["README.md"], "exact on-disk spelling must change")
  }

  /// A refused case-only rename fails in one step: no hidden name in between.
  func testARefusedCaseOnlyRenameLeavesTheItemAsItWas() throws {
    guard try sandbox.isCaseInsensitive() else { throw XCTSkip("case-sensitive volume") }
    let folder = try sandbox.dir("sealed")
    let lower = try sandbox.file("readme.md", bytes: 2, in: folder)
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    XCTAssertThrowsError(try ops.rename(lower, to: "README.md")) { error in
      XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
      XCTAssertEqual((error as NSError).code, Int(EACCES))
    }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["readme.md"])
  }

  func testTrashMovesItemsAndReturnsRecords() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let records = try ops.trash([a, b])
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(records.map(\.original), [a.standardizedFileURL, b.standardizedFileURL])
    XCTAssertFalse(sandbox.exists(a))
    XCTAssertTrue(FileManager.default.fileExists(atPath: records[0].trashed.path))
  }

  /// The test Trash stands in for the system's: inside the sandbox, recognised
  /// as a Trash by its name, and a clash there gets a keep-both name as well.
  func testTrashGoesIntoTheSandboxAndNumbersClashes() throws {
    let first = try ops.trash([try sandbox.file("a.txt", bytes: 1)])
    let second = try ops.trash([try sandbox.file("a.txt", bytes: 2)])
    let trashed = (first + second).map(\.trashed)
    XCTAssertEqual(trashed.map(\.lastPathComponent), ["a.txt", "a 2.txt"])
    for url in trashed {
      XCTAssertTrue(FSIdentity.path(url.path, isInside: sandbox.trash.standardizedFileURL.path))
      XCTAssertTrue(FileReference.isInTrash(url))
    }
    XCTAssertFalse(
      FSIdentity.path(trashed[0].path, isInside: sandbox.root.standardizedFileURL.path),
      "a listing of the root never shows what was trashed")
  }

  func testTrashMissingItemReportsPartialProgress() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let missing = sandbox.root.appendingPathComponent("missing.txt")
    XCTAssertThrowsError(try ops.trash([a, missing])) { error in
      guard case .partialTrash(let done, let failed, _)? = error as? FileOperationError else {
        return XCTFail("expected partialTrash, got \(error)")
      }
      XCTAssertEqual(done.count, 1)
      XCTAssertEqual(failed, missing)
    }
  }

  /// An item on a volume without a Trash does not stop the others, and is
  /// never deleted here: the caller asks about it.
  func testAnItemWithoutATrashIsLeftAndTheOthersAreTrashed() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let c = try sandbox.file("c.txt", bytes: 1)
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [b.path])
    XCTAssertThrowsError(try ops.trash([a, b, c])) { error in
      guard case .untrashable(let done, let items)? = error as? FileOperationError else {
        return XCTFail("expected untrashable, got \(error)")
      }
      XCTAssertEqual(done.map(\.original.lastPathComponent), ["a.txt", "c.txt"])
      XCTAssertEqual(items, [b])
    }
    XCTAssertTrue(sandbox.exists(b))
    XCTAssertFalse(sandbox.exists(a))
    XCTAssertFalse(sandbox.exists(c))
  }

  /// A later failure stops the run, and still names the items passed over
  /// before it for having no Trash.
  func testAFailureAfterAnItemWithoutATrashStillNamesIt() throws {
    let b = try sandbox.file("b.txt", bytes: 1)
    let missing = sandbox.root.appendingPathComponent("missing.txt")
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [b.path])
    XCTAssertThrowsError(try ops.trash([b, missing])) { error in
      guard case .partialTrash(_, let failed, let reason)? = error as? FileOperationError else {
        return XCTFail("expected partialTrash, got \(error)")
      }
      XCTAssertEqual(failed, missing)
      XCTAssertTrue(reason.contains("b.txt"), reason)
    }
    XCTAssertTrue(sandbox.exists(b))
  }

  /// A full volume is not one without a Trash: the run stops, the item is
  /// named with the reason, and nothing is offered for permanent deletion.
  func testATrashWithoutRoomStopsAndLeavesTheItem() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let c = try sandbox.file("c.txt", bytes: 1)
    FileOperations.trashLocation = .folderFull(sandbox.trash, refused: [b.path])
    XCTAssertThrowsError(try ops.trash([a, b, c])) { error in
      guard case .partialTrash(let done, let failed, let reason)? = error as? FileOperationError
      else { return XCTFail("expected partialTrash, got \(error)") }
      XCTAssertEqual(done.map(\.original.lastPathComponent), ["a.txt"])
      XCTAssertEqual(failed, b)
      XCTAssertFalse(reason.isEmpty)
    }
    XCTAssertTrue(sandbox.exists(b))
    XCTAssertTrue(sandbox.exists(c), "nothing after the failure is touched")
  }

  /// What the system answers before anything was trashed on a volume.
  func testAVolumeWhoseTrashIsNotMadeYetIsNotOneWithoutATrash() {
    func answer(_ cause: Int32?) -> NSError {
      let beneath = cause.map { NSError(domain: NSPOSIXErrorDomain, code: Int($0)) }
      return NSError(
        domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError,
        userInfo: beneath.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }
    XCTAssertTrue(FileOperations.mayHaveTrash(afterLookup: answer(ENOENT), isLocal: true))
    XCTAssertFalse(FileOperations.mayHaveTrash(afterLookup: answer(ENOENT), isLocal: false))
    XCTAssertFalse(FileOperations.mayHaveTrash(afterLookup: answer(ENOTSUP), isLocal: true))
    XCTAssertFalse(FileOperations.mayHaveTrash(afterLookup: answer(nil), isLocal: true))
    let full = CocoaError(.fileWriteOutOfSpace)
    XCTAssertTrue(FileOperations.mayHaveTrash(afterLookup: full, isLocal: false))
  }

  func testCreateFolderUsesKeepBothNames() throws {
    let first = try ops.createFolder(in: sandbox.root)
    let second = try ops.createFolder(in: sandbox.root)
    XCTAssertEqual(first.lastPathComponent, "untitled folder")
    XCTAssertEqual(second.lastPathComponent, "untitled folder 2")
    XCTAssertTrue(sandbox.exists(second))
    XCTAssertThrowsError(try ops.createFolder(in: sandbox.root, name: "a/b"))
  }

  /// A list may name a folder and an item inside it (search results): the
  /// item goes with the folder, and the rest of the list goes too.
  func testDeletePermanentlyOfAFolderAndAnItemInsideItTakesTheWholeList() throws {
    let folder = try sandbox.dir("Reports")
    let inside = try sandbox.file("draft.txt", in: folder)
    let other = try sandbox.file("other.txt")
    try ops.deletePermanently([folder, inside, other, other])
    XCTAssertFalse(sandbox.exists(folder))
    XCTAssertFalse(sandbox.exists(other))
  }

  func testDeletePermanentlyAndMoveItemKeepBoth() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    try ops.deletePermanently([a])
    XCTAssertFalse(sandbox.exists(a))

    let dest = try sandbox.dir("dest")
    try sandbox.file("x.txt", in: dest)
    let src = try sandbox.file("x.txt", bytes: 5)
    let moved = try ops.moveItem(src, into: dest)
    XCTAssertEqual(moved.lastPathComponent, "x 2.txt")
    XCTAssertFalse(sandbox.exists(src))
  }

  // MARK: Copy / move

  func testCopyIntoOtherFolderAndOntoItself() throws {
    let src = try sandbox.file("doc.txt", bytes: 4)
    let dest = try sandbox.dir("dest")
    let created = try ops.copy([src], into: dest)
    XCTAssertEqual(created.map(\.lastPathComponent), ["doc.txt"])
    XCTAssertTrue(sandbox.exists(src), "copy keeps the source")

    let dup = try ops.copy([src], into: sandbox.root)
    XCTAssertEqual(dup.map(\.lastPathComponent), ["doc 2.txt"], "copy onto itself makes 'name 2'")
  }

  func testMoveSkipsSameFolderRejectsOwnDescendantAndKeepsBoth() throws {
    let folder = try sandbox.dir("folder")
    let inner = try sandbox.dir("inner", in: folder)
    XCTAssertEqual(try ops.move([folder], into: sandbox.root), [], "same folder is a no-op")

    XCTAssertThrowsError(try ops.move([folder], into: inner)) { error in
      guard case .partialMove(let moved, let failed, _)? = error as? FileOperationError else {
        return XCTFail("expected partialMove, got \(error)")
      }
      XCTAssertTrue(moved.isEmpty)
      XCTAssertEqual(failed, folder)
    }
    XCTAssertTrue(sandbox.exists(folder), "rejected move must not mutate")

    let dest = try sandbox.dir("dest")
    try sandbox.file("f.txt", in: dest)
    let src = try sandbox.file("f.txt", bytes: 2)
    let records = try ops.move([src], into: dest)
    XCTAssertEqual(records.map(\.to.lastPathComponent), ["f 2.txt"])
    XCTAssertFalse(sandbox.exists(src))
  }

  /// What lands in records keeps the caller's spelling: a
  /// `/private/var/…` path stays one, before and after the item moves.
  func testRenameAndMoveKeepTheCallersSpelling() throws {
    let file = try sandbox.file("a.txt")
    guard file.path.hasPrefix("/var/") else { throw XCTSkip("the sandbox is not under /var") }
    let spelled = URL(fileURLWithPath: "/private" + file.path)
    let renamed = try ops.rename(spelled, to: "b.txt")
    XCTAssertTrue(renamed.path.hasPrefix("/private/var/"), renamed.path)
    let dir = try sandbox.dir("d")
    let moved = try ops.move([renamed], into: dir)
    XCTAssertEqual(moved.first?.from.path, renamed.path)
    XCTAssertNotNil(moved.first?.fingerprint, "a local move remembers the entry it left")
  }

  /// The same name in another Unicode form is the same name: nothing changes.
  func testARenameToAnotherUnicodeFormOfTheSameNameIsANoOp() throws {
    let url = try sandbox.file("caf\u{E9}.txt", bytes: 1)
    let renamed = try ops.rename(url, to: "cafe\u{301}.txt")
    XCTAssertEqual(renamed, url)
    let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
    XCTAssertEqual(names, ["caf\u{E9}.txt"], "one item, under the same name")
  }
}
