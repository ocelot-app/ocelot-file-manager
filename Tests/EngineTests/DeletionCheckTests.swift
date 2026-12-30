import XCTest

/// Only the items a permanent-delete question showed are deleted when it is
/// answered, however long the answer took.
final class DeletionCheckTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testAnItemEditedInPlaceIsStillTheOneAsked() throws {
    let file = try sandbox.file("notes.txt", bytes: 3)
    let check = DeletionCheck.taking([file])
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("more".utf8))
    try handle.close()
    XCTAssertEqual(check.sort([file]), DeletionCheck.Outcome(deletable: [file]))
  }

  /// An atomic save, a sync client, a new download under the old name: a
  /// new entry at the path is not what the user chose to delete.
  func testAnItemReplacedMeanwhileIsNotDeletable() throws {
    let file = try sandbox.file("report.pdf", bytes: 3)
    let check = DeletionCheck.taking([file])
    try FileManager.default.removeItem(at: file)
    try sandbox.file("report.pdf", bytes: 3)
    XCTAssertEqual(check.sort([file]), DeletionCheck.Outcome(changed: [file]))
  }

  func testAFolderReplacedByAFileOrGoneIsNotDeletable() throws {
    let folder = try sandbox.dir("Album")
    let gone = try sandbox.file("gone.txt")
    let check = DeletionCheck.taking([folder, gone])
    try FileManager.default.removeItem(at: folder)
    try sandbox.file("Album")
    try FileManager.default.removeItem(at: gone)
    XCTAssertEqual(
      check.sort([folder, gone]), DeletionCheck.Outcome(changed: [folder], gone: [gone]))
  }

  func testAFolderWhoseContentsChangedIsStillTheOneAsked() throws {
    let folder = try sandbox.dir("Album")
    let check = DeletionCheck.taking([folder])
    try sandbox.file("new.jpg", in: folder)
    XCTAssertEqual(check.sort([folder]), DeletionCheck.Outcome(deletable: [folder]))
  }

  /// An item that was already missing when the question was asked has no
  /// fingerprint: whatever appears there later is not it.
  func testAnItemMissingAtTheQuestionIsNeverDeletable() throws {
    let path = sandbox.root.appendingPathComponent("later.txt")
    let check = DeletionCheck.taking([path])
    try sandbox.file("later.txt")
    XCTAssertEqual(check.sort([path]), DeletionCheck.Outcome(changed: [path]))
  }

  func testAServerItemPassesThrough() throws {
    let remote = try XCTUnwrap(URL(string: "davs://example.invalid/a.txt"))
    XCTAssertEqual(
      DeletionCheck.taking([remote]).sort([remote]), DeletionCheck.Outcome(deletable: [remote]))
  }
}
