import XCTest

/// Delete Permanently deletes only what its question showed, and an item on
/// a volume without a Trash is asked about alone, never with the others.
@MainActor
final class PermanentDeleteTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    FileOperations.trashLocation = .folder(harness.trash)
    harness.tearDown()
  }

  private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  func testTheAnswerDeletesTheItemsAsked() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    pane.selection = [a.path, b.path]
    pane.requestPermanentDelete()
    XCTAssertTrue(exists(a), "nothing goes before the answer")
    pane.confirmPermanentDelete()
    let gone = await waitUntil { !self.exists(a) && !self.exists(b) }
    XCTAssertTrue(gone)
    XCTAssertNil(pane.alertMessage)
  }

  /// Search results can hold a folder and a file inside it. The question
  /// counts what goes by name, and every selected item is deleted.
  func testAFolderAndAFileInsideItAmongSearchResultsAllGoWithNoError() async throws {
    let folder = try harness.dir("Reports 2025")
    let inside = try harness.file("report-draft.txt", in: folder)
    let other = try harness.file("zz report other.txt")
    let pane = await harness.pane()
    pane.searchText = "report"
    let found = await waitUntil { pane.showsSearchResults && pane.items.count == 3 }
    XCTAssertTrue(found, "\(pane.items.map(\.name))")
    pane.selection = Set(pane.items.map(\.id))
    pane.requestPermanentDelete()
    XCTAssertEqual(
      Set(pane.pendingPermanentDelete?.map(\.name) ?? []), ["Reports 2025", "zz report other.txt"],
      "the file inside goes with its folder")
    pane.confirmPermanentDelete()
    let gone = await waitUntil { !self.exists(folder) && !self.exists(other) && !pane.isMutating }
    XCTAssertTrue(gone)
    XCTAssertFalse(exists(inside))
    XCTAssertNil(pane.alertMessage)
  }

  /// Minutes may pass before the answer: another app may put a new file
  /// under the old name meanwhile, and that file is not deleted.
  func testAnItemReplacedWhileTheQuestionWasOpenIsNotDeleted() async throws {
    let a = try harness.file("a.txt")
    let replaced = try harness.file("report.pdf", bytes: 3)
    let pane = await harness.pane()
    pane.selection = [a.path, replaced.path]
    pane.requestPermanentDelete()
    _ = await pane.pendingDeleteCheck?.value
    try FileManager.default.removeItem(at: replaced)
    try harness.file("report.pdf", bytes: 3)  // a new download under the old name

    pane.confirmPermanentDelete()
    let answered = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(answered)
    XCTAssertFalse(exists(a), "the item asked about went")
    XCTAssertTrue(exists(replaced), "the new one stays")
    XCTAssertTrue(pane.alertMessage?.contains("report.pdf") ?? false, pane.alertMessage ?? "")
  }

  /// One item without a Trash: the others go to the Trash at once (one Undo
  /// step), and the question names only that one.
  func testOnlyTheItemWithoutATrashIsAskedAbout() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    FileOperations.trashLocation = .folderRefusing(harness.trash, refused: [b.path])
    pane.asksBeforeTrash = { false }
    pane.selection = [a.path, b.path]
    pane.requestTrash()
    let asked = await waitUntil { pane.pendingPermanentDelete != nil }
    XCTAssertTrue(asked)
    XCTAssertEqual(pane.pendingPermanentDelete?.map(\.id), [b.path])
    XCTAssertTrue(pane.pendingDeleteMessage.contains("moved to the Trash"))
    XCTAssertFalse(exists(a), "trashed")
    XCTAssertTrue(exists(b), "waits for the answer")
    let undoable = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(undoable)
    await harness.undo.undo()
    XCTAssertTrue(exists(a), "the trashed one comes back")
  }

  /// Duplicates and other callers of `moveToTrash` never delete: an item
  /// without a Trash stays and the alert names it.
  func testMoveToTrashLeavesAnItemWithoutATrash() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    FileOperations.trashLocation = .folderRefusing(harness.trash, refused: [b.path])
    let trashed = await pane.moveToTrash([a, b])
    XCTAssertEqual(trashed.map(\.lastPathComponent), ["a.txt"])
    XCTAssertTrue(exists(b))
    XCTAssertNil(pane.pendingPermanentDelete)
    XCTAssertTrue(pane.alertMessage?.contains("b.txt") ?? false, pane.alertMessage ?? "")
  }

  /// A full volume has a Trash: the item stays and is named, and nobody is
  /// asked to delete it for good. What went before it is one Undo step.
  func testATrashWithoutRoomNeverOffersToDeleteForGood() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    FileOperations.trashLocation = .folderFull(harness.trash, refused: [b.path])
    pane.asksBeforeTrash = { false }
    pane.selection = [a.path, b.path]
    pane.requestTrash()
    let told = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(told)
    XCTAssertTrue(pane.alertMessage?.contains("b.txt") ?? false, pane.alertMessage ?? "")
    XCTAssertNil(pane.pendingPermanentDelete)
    XCTAssertTrue(exists(b))
    XCTAssertFalse(exists(a))
    let undoable = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(undoable)
    await harness.undo.undo()
    XCTAssertTrue(exists(a), "the trashed one comes back")
  }

  // MARK: Replace where the item has no Trash

  /// Replace on a volume without a Trash asks once; No leaves both items,
  /// Yes replaces. Either way the center is free afterwards.
  private func replaceWithoutTrash(answer: Bool) async throws -> (old: URL, source: URL) {
    let destination = try harness.dir("dst")
    let old = try harness.file("f.txt", in: destination, bytes: 9)
    let source = try harness.file("f.txt", bytes: 1)
    FileOperations.trashLocation = .folderRefusing(harness.trash, refused: [old.path])
    let center = harness.operations
    Task {
      _ = await waitUntil { center.pending != nil }
      guard let pending = center.pending, let conflict = pending.plan.conflicts.first else {
        return
      }
      pending.decide(.proceed(resolutions: [conflict.id: .replace], mergePolicy: .skip))
      _ = await waitUntil { center.pendingPermanentReplace != nil }
      center.answerPermanentReplace(answer)
    }
    _ = await center.run(kind: .copy, sources: [source], destination: destination)
    XCTAssertFalse(center.isRunning)
    XCTAssertNil(center.pendingPermanentReplace)
    return (old, source)
  }

  private func size(of url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
  }

  func testReplaceWithoutATrashAsksAndNoLeavesBoth() async throws {
    let (old, source) = try await replaceWithoutTrash(answer: false)
    XCTAssertEqual(try size(of: old), 9)
    XCTAssertTrue(exists(source))
    XCTAssertNil(harness.operations.alertMessage, "declining is not a failure")
  }

  func testReplaceWithoutATrashAsksAndYesReplaces() async throws {
    let (old, source) = try await replaceWithoutTrash(answer: true)
    XCTAssertEqual(try size(of: old), 1)
    XCTAssertTrue(exists(source), "a copy keeps its source")
    XCTAssertNil(harness.operations.alertMessage)
  }
}
