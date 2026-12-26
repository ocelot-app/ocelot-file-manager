import XCTest

/// A new name never lands on another item, never leaves the folder, and
/// is the name the user typed.
final class NameSafetyTests: XCTestCase {
  var sandbox: Sandbox!
  let ops = FileOperations()
  private var fm: FileManager { FileManager.default }

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testARenameOntoALinkThatLeadsNowhereIsRefused() throws {
    let file = try sandbox.file("a.txt", bytes: 3)
    let link = sandbox.root.appendingPathComponent("dangling")
    try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "nowhere")

    XCTAssertThrowsError(try ops.rename(file, to: "dangling")) { error in
      XCTAssertEqual(error as? FileOperationError, .destinationExists(link))
    }
    XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "nowhere")
    XCTAssertTrue(sandbox.exists(file))
  }

  func testARenameOntoAnEmptyFolderIsRefused() throws {
    let folder = try sandbox.dir("Album")
    let empty = try sandbox.dir("Empty")
    try sandbox.file("a.txt", bytes: 3, in: folder)

    // A plain rename(2) of a folder replaces an empty folder without a word.
    XCTAssertThrowsError(try ops.rename(folder, to: "Empty")) { error in
      XCTAssertEqual(error as? FileOperationError, .destinationExists(empty))
    }
    XCTAssertEqual(treeSnapshot(folder), ["a.txt"])
    XCTAssertEqual(treeSnapshot(empty), [])
  }

  func testNamesThatAreNotOneNameInThisFolderAreRefused() throws {
    let file = try sandbox.file("a.txt", bytes: 3)
    let long = String(repeating: "n", count: 256)
    for name in ["", " ", ".", "..", "../up", "x/a", "/abs", " lead", "trail ", "x\0y", "\0"] {
      XCTAssertThrowsError(try ops.rename(file, to: name), name.debugDescription) { error in
        XCTAssertEqual(error as? FileOperationError, .invalidName(name), name.debugDescription)
      }
    }
    XCTAssertThrowsError(try ops.rename(file, to: long), "longer than a name can be")
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: sandbox.root.path), ["a.txt"])
    XCTAssertThrowsError(try ops.createFolder(in: sandbox.root, name: "x\0y"))
  }

  func testAKeepBothNamePassesOverALinkThatLeadsNowhere() throws {
    let file = try sandbox.file("a.txt", bytes: 3)
    try sandbox.file("a 2.txt")
    try fm.createSymbolicLink(
      atPath: sandbox.root.appendingPathComponent("a 3.txt").path, withDestinationPath: "nowhere")
    let free = KeepBothNamer.uniqueURL(for: file, in: sandbox.root, isDirectory: false) {
      FSIdentity.exists($0)
    }
    XCTAssertEqual(free.lastPathComponent, "a 4.txt", "the link holds its name")
  }
}
