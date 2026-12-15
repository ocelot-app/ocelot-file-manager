import XCTest

final class FileReferenceTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testFollowsRenameOfItemAndOfAncestor() throws {
    let parent = try sandbox.dir("parent")
    let child = try sandbox.dir("child", in: parent)
    let ref = try XCTUnwrap(FileReference(url: child))
    XCTAssertEqual(ref.resolve(), child.standardizedFileURL)

    try FileManager.default.moveItem(at: child, to: parent.appendingPathComponent("renamed"))
    XCTAssertEqual(ref.resolve()?.lastPathComponent, "renamed")

    try FileManager.default.moveItem(at: parent, to: sandbox.root.appendingPathComponent("parent2"))
    XCTAssertEqual(ref.resolve()?.pathComponents.suffix(2), ["parent2", "renamed"])
  }

  func testResolvesToNilWhenDeleted() throws {
    let dir = try sandbox.dir("gone")
    let ref = try XCTUnwrap(FileReference(url: dir))
    try FileManager.default.removeItem(at: dir)
    XCTAssertNil(ref.resolve())
    XCTAssertNil(FileReference(url: sandbox.root.appendingPathComponent("never")))
  }

  func testTrashDetection() {
    XCTAssertTrue(FileReference.isInTrash(URL(fileURLWithPath: "/Users/x/.Trash/folder")))
    XCTAssertTrue(FileReference.isInTrash(URL(fileURLWithPath: "/Volumes/USB/.Trashes/501/f")))
    XCTAssertFalse(FileReference.isInTrash(URL(fileURLWithPath: "/Users/x/Trash")))
  }
}
