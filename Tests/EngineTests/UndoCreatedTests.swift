import XCTest

/// Undo of a step that created items: a new folder, document or link still
/// as made is deleted outright (nothing to miss, no Trash clutter, and it
/// works on a disk without a Trash); anything touched since, and every copy,
/// goes to the Trash as before.
final class UndoCreatedTests: XCTestCase {
  var sandbox: Sandbox!
  var stack = UndoStack()
  let ops = FileOperations()

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    stack = UndoStack()
  }
  override func tearDown() { sandbox.tearDown() }

  /// What is in the test's Trash; the folder appears with its first item.
  private func trashed() throws -> [String] {
    guard sandbox.exists(sandbox.trash) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: sandbox.trash.path).sorted()
  }

  func testAnEmptyNewFolderIsDeletedAndLeavesNothingToRedo() throws {
    let folder = try sandbox.dir("untitled folder")
    stack.push(.create(title: "New Folder", [.disposable(folder)]))
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(folder))
    XCTAssertEqual(try trashed(), [], "not in the Trash")
    XCTAssertFalse(stack.canRedo, "nothing in the Trash to bring back")
  }

  /// Finder writes .DS_Store into any folder it shows: that is not content.
  func testANewFolderHoldingOnlySystemFilesIsStillUntouched() throws {
    let folder = try sandbox.dir("untitled folder")
    stack.push(.create(title: "New Folder", [.disposable(folder)]))
    try sandbox.file(".DS_Store", bytes: 6, in: folder)
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(folder))
    XCTAssertEqual(try trashed(), [])
  }

  func testANewFolderThatGotAFileGoesToTheTrash() throws {
    let folder = try sandbox.dir("untitled folder")
    stack.push(.create(title: "New Folder", [.disposable(folder)]))
    try sandbox.file("notes.txt", bytes: 3, in: folder)
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(folder))
    XCTAssertEqual(try trashed(), ["untitled folder"])
    XCTAssertTrue(stack.canRedo)
  }

  func testANewDocumentIsDeletedUnlessEdited() throws {
    let kept = try sandbox.file("untitled.txt", bytes: 0)
    stack.push(.create(title: "New Document", [.disposable(kept)]))
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(kept))
    XCTAssertEqual(try trashed(), [])

    let edited = try sandbox.file("draft.txt", bytes: 0)
    stack.push(.create(title: "New Document", [.disposable(edited)]))
    try Data("my text".utf8).write(to: edited)
    try stack.undo(using: ops)
    XCTAssertEqual(try trashed(), ["draft.txt"], "edited: to the Trash")
  }

  /// A link holds no data: deleting it never touches what it points at.
  func testANewLinkIsDeletedAndItsTargetStays() throws {
    let target = try sandbox.file("report.pdf", bytes: 4)
    let link = sandbox.root.appendingPathComponent("report link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    stack.push(.create(title: "Make Symbolic Link", [.disposable(link)]))
    try stack.undo(using: ops)
    XCTAssertFalse(FSIdentity.exists(link))
    XCTAssertTrue(sandbox.exists(target))
    XCTAssertEqual(try trashed(), [])
  }

  /// The original of a copy may be gone since: a copy is never deleted outright.
  func testACopyGoesToTheTrashEvenUntouched() throws {
    let copy = try sandbox.file("photo copy.jpg", bytes: 5)
    stack.push(.copy(created: [.of(copy)]))
    try stack.undo(using: ops)
    XCTAssertEqual(try trashed(), ["photo copy.jpg"])
  }

  /// On a disk without a Trash an untouched new folder still goes; a
  /// touched one stays, with a reason that says what Undo would have meant.
  func testWithoutATrashOnlyTheUntouchedGo() throws {
    let empty = try sandbox.dir("empty")
    let filled = try sandbox.dir("filled")
    FileOperations.trashLocation = .folderRefusing(
      sandbox.trash, refused: [empty.path, filled.path])
    stack.push(.create(title: "New Folder", [.disposable(empty)]))
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(empty))

    stack.push(.create(title: "New Folder", [.disposable(filled)]))
    try sandbox.file("notes.txt", bytes: 3, in: filled)
    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(_, _, _, let reason) = error else {
        return XCTFail("\(error)")
      }
      XCTAssertEqual(reason, String(localized: "Here it can only be deleted immediately."))
    }
    XCTAssertTrue(sandbox.exists(filled.appendingPathComponent("notes.txt")))
  }

  func testTheTrashedCreatedItemsAreNamedForTheNote() throws {
    let copy = try sandbox.file("a copy.txt", bytes: 1)
    let folder = try sandbox.dir("untitled folder")
    let op = FileOp.composite(
      title: "Paste", [.copy(created: [.of(copy)]), .create(title: "x", [.disposable(folder)])])
    let inverse = try UndoStack.applyInverse(of: op, using: ops)
    XCTAssertEqual(op.trashedCreated(by: inverse), [copy], "the deleted folder is not named")
  }
}
