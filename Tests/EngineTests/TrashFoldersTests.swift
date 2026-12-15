import XCTest

/// The Trash folder itself is never deleted, moved or renamed; what is in it,
/// and a link that merely points at it, stay ordinary items.
final class TrashFoldersTests: XCTestCase {
  var sandbox: Sandbox!
  let ops = FileOperations()

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    try FileManager.default.createDirectory(at: sandbox.trash, withIntermediateDirectories: true)
    try Data("kept".utf8).write(to: sandbox.trash.appendingPathComponent("old.txt"))
  }
  override func tearDown() { sandbox.tearDown() }

  private func assertRefused(
    _ work: () throws -> Void, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try work(), file: file, line: line) { error in
      guard case .trashFolder? = error as? FileOperationError else {
        return XCTFail("expected trashFolder, got \(error)", file: file, line: line)
      }
    }
    XCTAssertTrue(
      sandbox.exists(sandbox.trash.appendingPathComponent("old.txt")), file: file, line: line)
  }

  func testTheTrashIsNeitherTrashedNorDeletedNorRenamedNorMoved() throws {
    let other = try sandbox.file("other.txt")
    assertRefused { _ = try ops.trash([other, sandbox.trash]) }
    XCTAssertTrue(sandbox.exists(other), "refused before anything was trashed")
    assertRefused { try ops.deletePermanently([sandbox.trash]) }
    assertRefused { _ = try ops.rename(sandbox.trash, to: "Trash") }
    assertRefused { _ = try ops.move([sandbox.trash], into: try sandbox.dir("elsewhere")) }
  }

  func testItemsInsideTheTrashAreOrdinary() throws {
    let old = sandbox.trash.appendingPathComponent("old.txt")
    try ops.deletePermanently([old])
    XCTAssertFalse(sandbox.exists(old))
  }

  /// A path through a linked folder still names the Trash; a link pointing at
  /// the Trash is only a link, and removing it removes the link alone.
  func testLinksAreJudgedByWhatTheyAre() throws {
    let base = sandbox.trash.deletingLastPathComponent()
    let viaLink = sandbox.root.appendingPathComponent("base-link")
    try FileManager.default.createSymbolicLink(at: viaLink, withDestinationURL: base)
    XCTAssertTrue(TrashFolders.contains(viaLink.appendingPathComponent(".Trash")))

    let pointer = sandbox.root.appendingPathComponent("trash-link")
    try FileManager.default.createSymbolicLink(at: pointer, withDestinationURL: sandbox.trash)
    XCTAssertFalse(TrashFolders.contains(pointer))
    try ops.deletePermanently([pointer])
    XCTAssertTrue(sandbox.exists(sandbox.trash.appendingPathComponent("old.txt")))
  }

  func testAMoveOfTheTrashIsRejectedAndACopyIsNot() throws {
    let dest = try sandbox.dir("dest")
    let move = ConflictScanner().scan(kind: .move, sources: [sandbox.trash], destination: dest)
    XCTAssertTrue(move.steps.isEmpty)
    XCTAssertEqual(move.rejected.map(\.source), [sandbox.trash])
    let copy = ConflictScanner().scan(kind: .copy, sources: [sandbox.trash], destination: dest)
    XCTAssertEqual(copy.steps.count, 1)
  }

  func testOrdinaryFoldersNamedLikeATrashAreOrdinary() throws {
    XCTAssertFalse(TrashFolders.contains(try sandbox.dir(".Trash", in: try sandbox.dir("a"))))
    XCTAssertFalse(TrashFolders.contains(try sandbox.dir(".Trashes", in: try sandbox.dir("b"))))
  }
}
