import XCTest

/// Names the rename field cannot show as they are: confirming them unedited
/// must rename nothing.
@MainActor
final class PaneModelRenameTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// The folder-icon file is "Icon" + CR: Enter in the field, whether the
  /// field kept the CR or dropped it, is no edit. Neither is Enter on a name
  /// with a leading space, which trimming alone would change.
  func testAFieldConfirmedWithoutAnEditIsUntouched() {
    XCTAssertTrue(PaneModel.isUntouched("Icon\r", name: "Icon\r"))
    XCTAssertTrue(PaneModel.isUntouched("Icon", name: "Icon\r"))
    XCTAssertTrue(PaneModel.isUntouched(" a.txt", name: " a.txt"))
    XCTAssertFalse(PaneModel.isUntouched("Folder Icon", name: "Icon\r"))
    XCTAssertFalse(PaneModel.isUntouched("a.txt", name: " a.txt"), "the space removed by hand")
  }

  /// An edit still renames, trimmed as before.
  func testAnEditedNameIsTrimmedAndApplied() async throws {
    let icon = try harness.file("Icon\r")
    let pane = await harness.pane()
    pane.selection = [icon.path]
    pane.beginRename()
    XCTAssertEqual(pane.renamingID, icon.path)
    pane.commitRename(" Folder Icon ")
    let renamed = harness.root.appendingPathComponent("Folder Icon")
    let done = await waitUntil { FileManager.default.fileExists(atPath: renamed.path) }
    XCTAssertTrue(done)
    XCTAssertFalse(FileManager.default.fileExists(atPath: icon.path))
  }
}
