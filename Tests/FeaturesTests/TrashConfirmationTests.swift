import XCTest

/// Delete asks before moving to the Trash, unless the user turned that off.
/// The harness gives every test a Trash folder of its own.
@MainActor
final class TrashConfirmationTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testDeleteAsksFirstAndTrashesOnlyAfterTheAnswer() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.asksBeforeTrash = { true }
    pane.selection = [file.path]
    pane.requestTrash()
    XCTAssertEqual(pane.pendingTrash?.map(\.id), [file.path])
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: file.path), "nothing moves before the answer")
    pane.confirmTrash()
    XCTAssertNil(pane.pendingTrash)
    let gone = await waitUntil { !FileManager.default.fileExists(atPath: file.path) }
    XCTAssertTrue(gone)
    try await putBack(file)
  }

  /// The trashing can be undone.
  private func putBack(_ file: URL) async throws {
    let undoable = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(undoable, "it can be put back")
    await harness.undo.undo()
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "back from the Trash")
  }

  func testCancelLeavesTheFileWhereItIs() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.asksBeforeTrash = { true }
    pane.selection = [file.path]
    pane.requestTrash()
    pane.pendingTrash = nil  // Cancel
    try await Task.sleep(for: .milliseconds(200))  // proving nothing happens
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  /// While the question is open another app may put a different file under
  /// a name it shows: that file was never chosen, and stays.
  func testAnItemReplacedWhileTheQuestionIsOpenIsNotTrashed() async throws {
    let replaced = try harness.file("a.txt")
    let same = try harness.file("b.txt")
    let pane = await harness.pane()
    pane.asksBeforeTrash = { true }
    pane.selection = [replaced.path, same.path]
    pane.requestTrash()
    XCTAssertEqual(pane.pendingTrash?.count, 2)
    let fresh = harness.root.appendingPathComponent(UUID().uuidString)
    try Data("another file".utf8).write(to: fresh)
    _ = try FileManager.default.replaceItemAt(replaced, withItemAt: fresh)

    pane.confirmTrash()
    let gone = await waitUntil { !FileManager.default.fileExists(atPath: same.path) }
    XCTAssertTrue(gone, "the item that is still the same goes")
    let said = await waitUntil { pane.alertMessage != nil && !pane.isMutating }
    XCTAssertTrue(said, "the other one is named")
    XCTAssertEqual(try String(contentsOf: replaced, encoding: .utf8), "another file")
  }

  func testWithTheQuestionOffDeleteTrashesAtOnce() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.asksBeforeTrash = { false }
    pane.selection = [file.path]
    pane.requestTrash()
    XCTAssertNil(pane.pendingTrash)
    let gone = await waitUntil { !FileManager.default.fileExists(atPath: file.path) }
    XCTAssertTrue(gone)
    try await putBack(file)
  }
}
