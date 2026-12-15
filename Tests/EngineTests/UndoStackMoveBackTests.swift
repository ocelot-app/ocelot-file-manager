import XCTest

/// The undo of a move to another volume is a move to another volume again:
/// copied with a bar and Cancel, the original removed entry by entry. The
/// tests have one volume, so the volume check says "another" for them.
final class UndoStackMoveBackTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func acrossVolumes(_ hooks: TransferHooks? = nil) -> FileOperations {
    var operations = FileOperations()
    operations.isSameVolume = { _, _ in false }
    operations.transfer = hooks
    return operations
  }

  /// `count` files in a folder `name`, moved into `dest`: the record Undo gets.
  private func movedFolder(_ name: String, files count: Int, into dest: URL) throws -> MoveRecord {
    let folder = try sandbox.dir(name)
    for index in 0..<count { try sandbox.file("f\(index).txt", bytes: 3, in: folder) }
    return try XCTUnwrap(FileOperations().move([folder], into: dest).first)
  }

  func testTwoFoldersComeBackUnderOneBar() throws {
    let dest = try sandbox.dir("dest")
    let records = [
      try movedFolder("A", files: 3, into: dest), try movedFolder("B", files: 2, into: dest),
    ]
    let updates = LockedList<OperationProgress>()
    let hooks = TransferHooks(progress: { updates.append($0) }, note: { _ in })
    let inverse = try UndoStack.applyInverse(of: .move(records), using: acrossVolumes(hooks))

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [])
    for name in ["A", "B"] {
      let back = sandbox.root.appendingPathComponent(name)
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: back.path).count, name == "A" ? 3 : 2)
    }
    let totals = Set(updates.items.map(\.total))
    XCTAssertEqual(totals, [4 + 3], "each folder and its files, both items on one total")
    let done = updates.items.map(\.done)
    XCTAssertEqual(done, done.sorted(), "the bar never goes back")
    XCTAssertEqual(done.last, 7)
    guard case .move(let back) = inverse else { return XCTFail("\(inverse)") }
    XCTAssertEqual(Set(back.map(\.from.lastPathComponent)), ["A", "B"])
  }

  func testCancelLeavesTheItemWhereItIsAndTheStepToUndo() async throws {
    let dest = try sandbox.dir("dest")
    let record = try movedFolder("Album", files: 400, into: dest)
    let operations = acrossVolumes(
      TransferHooks(
        progress: { update in if update.done > 3 { withUnsafeCurrentTask { $0?.cancel() } } },
        note: { _ in }))
    var initial = UndoStack()
    initial.push(.move([record]))
    let stack = initial
    let undone = Task { () -> (UndoStack, Error?) in
      var local = stack
      do {
        try local.undo(using: operations)
        return (local, nil)
      } catch {
        return (local, error)
      }
    }
    let (after, error) = await undone.value
    guard case UndoError.partial(_, _, _, let reason)? = error as? UndoError else {
      return XCTFail("\(String(describing: error))")
    }
    XCTAssertTrue(reason.contains("cancelled"), reason)
    XCTAssertEqual(after.undoOps, [.move([record])], "the step stays to be undone")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: record.to.path).count, 400,
      "the original is whole")
    XCTAssertFalse(sandbox.exists(record.from), "the partial copy is gone")
  }

  func testOnlyALocalMoveToAnotherVolumeCopies() throws {
    let dest = try sandbox.dir("dest")
    let record = try movedFolder("A", files: 1, into: dest)
    XCTAssertTrue(FileOp.move([record]).movesAcrossVolumes(using: acrossVolumes()))
    XCTAssertFalse(FileOp.move([record]).movesAcrossVolumes(using: FileOperations()))
    let composite = FileOp.composite(title: "Move", [.trash([]), .move([record])])
    XCTAssertTrue(composite.movesAcrossVolumes(using: acrossVolumes()))
    let server = try XCTUnwrap(URL(string: "https://example.com/dav/a.txt"))
    let remote = FileOp.move([MoveRecord(from: server, to: record.to)])
    XCTAssertFalse(
      remote.movesAcrossVolumes(using: acrossVolumes()), "a server's step runs as before")
    XCTAssertFalse(
      FileOp.rename(from: record.to, to: record.from).movesAcrossVolumes(using: acrossVolumes()))
  }
}
