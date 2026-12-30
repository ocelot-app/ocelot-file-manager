import XCTest

final class UndoStackTests: XCTestCase {
  var sandbox: Sandbox!
  var stack = UndoStack()
  let ops = FileOperations()

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    stack = UndoStack()
  }
  override func tearDown() { sandbox.tearDown() }

  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
  }

  func testRenameUndoRedo() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try ops.rename(a, to: "b.txt")
    stack.push(.rename(from: a.standardizedFileURL, to: b))
    XCTAssertEqual(stack.undoTitle, "Rename")

    let undone = try stack.undo(using: ops)
    XCTAssertEqual(undone, .rename(from: a.standardizedFileURL, to: b))
    XCTAssertEqual(try names(), ["a.txt"])
    XCTAssertTrue(stack.canRedo)

    try stack.redo(using: ops)
    XCTAssertEqual(try names(), ["b.txt"])
    XCTAssertTrue(stack.canUndo)
    XCTAssertFalse(stack.canRedo)
  }

  /// Renamed a.txt to b.txt, then another b.txt took that name (the first
  /// was moved away): Undo must not rename the newcomer to a.txt.
  func testUndoOfARenameLeavesAnItemThatTookTheNameSince() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try ops.rename(a, to: "b.txt")
    stack.push(.renamed(from: a.standardizedFileURL, to: b))
    let elsewhere = try sandbox.dir("elsewhere")
    _ = try ops.moveItem(b, into: elsewhere)
    try sandbox.file("b.txt", bytes: 5)

    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(nil, _, _, let reason)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertTrue(reason.contains("changed or replaced"), reason)
    }
    XCTAssertEqual(try names(), ["b.txt", "elsewhere"], "the newcomer keeps its name")
    XCTAssertFalse(stack.canUndo, "it cannot be carried out: it does not block the steps below")
    XCTAssertFalse(stack.canRedo, "and nothing happened, so there is nothing to redo")
  }

  /// Moved a, b and c; b's moved item is gone. Undo brings c back and stops
  /// at b; a stays to be undone by the next press instead of being lost.
  func testWhatAPartialUndoDidNotTryStaysToBeUndone() throws {
    let target = try sandbox.dir("target")
    let items = try ["a.txt", "b.txt", "c.txt"].map { try sandbox.file($0, bytes: 1) }
    let moved = try ops.move(items, into: target)
    stack.push(.move(moved))
    try FileManager.default.removeItem(at: moved[1].to)

    XCTAssertThrowsError(try stack.undo(using: ops))
    XCTAssertEqual(try names(), ["c.txt", "target"])
    XCTAssertEqual(stack.undoOps, [.move([moved[0]])], "a is still to be undone")
    guard case .move(let back)? = stack.peekRedo() else { return XCTFail("c's redo") }
    XCTAssertEqual(back.map(\.to.lastPathComponent), ["c.txt"])

    try stack.undo(using: ops)
    XCTAssertEqual(try names(), ["a.txt", "c.txt", "target"])
    XCTAssertEqual(stack.redoOps.count, 2, "both parts can be redone")
    try stack.redo(using: ops)
    try stack.redo(using: ops)
    XCTAssertEqual(try names(), ["target"])
  }

  /// A step registered while an undo ran sits above the op being undone: the
  /// op still leaves the stack (else it would be undone twice), and the new
  /// step clears the redo as any new step does.
  func testAStepRegisteredDuringAnUndoDoesNotLeaveTheUndoneOpBehind() {
    let first = FileOp.create(title: "New Folder", [])
    let newer = FileOp.create(title: "Compress", [])
    stack.push(first)
    stack.push(newer)
    stack.didUndo(first, inverse: .trash([]))
    XCTAssertEqual(stack.undoOps, [newer])
    XCTAssertFalse(stack.canRedo)
  }

  /// The Trash was emptied and another item trashed under the same name:
  /// Undo must not bring that one back in the first one's place.
  func testUndoOfATrashLeavesAnotherItemTrashedUnderTheSameName() throws {
    let first = try sandbox.file("report.pdf", bytes: 1)
    let records = try ops.trash([first])
    stack.push(.trash(records))
    let trashed = try XCTUnwrap(records.first?.trashed)
    try FileManager.default.removeItem(at: trashed)  // the Trash emptied
    try Data("someone else's".utf8).write(to: trashed)  // trashed later from elsewhere

    XCTAssertThrowsError(try stack.undo(using: ops))
    XCTAssertEqual(try names(), [], "nothing came back")
    XCTAssertTrue(sandbox.exists(trashed), "the other item stays in the Trash")
  }

  /// A batch rename undoes through the same check, one rename at a time.
  func testRenamesKeepTheirIdentityThroughUndoAndRedo() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try ops.rename(a, to: "b.txt")
    stack.push(.renamed(from: a.standardizedFileURL, to: b))
    try stack.undo(using: ops)
    try stack.redo(using: ops)
    try stack.undo(using: ops)
    XCTAssertEqual(try names(), ["a.txt"])
  }

  func testTrashUndoRestoresAndRedoReTrashes() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let records = try ops.trash([a])
    stack.push(.trash(records))

    try stack.undo(using: ops)
    XCTAssertEqual(try names(), ["a.txt"])
    XCTAssertEqual(stack.redoTitle, "Move to Trash", "Redo names what was undone")

    let redone = try stack.redo(using: ops)
    guard case .composite(_, let parts) = redone, case .copy(let created)? = parts.first else {
      return XCTFail("restore is recorded as created items: \(redone)")
    }
    XCTAssertEqual(created.map(\.url), [a.standardizedFileURL])
    XCTAssertEqual(try names(), [])
    XCTAssertEqual(stack.undoTitle, "Move to Trash")
  }

  /// Undo carries a step out with another kind of operation (an undone copy
  /// goes to the Trash), yet both menus keep naming the step the user took.
  func testUndoAndRedoKeepTheTitleOfTheStep() throws {
    let copy = try sandbox.file("copy.txt", bytes: 1)
    let archive = try sandbox.file("a.zip", bytes: 1)
    stack.push(.copy(created: [.of(copy)]))
    stack.push(.create(title: "Compress", [.of(archive)]))
    XCTAssertEqual(stack.undoTitle, "Compress")

    try stack.undo(using: ops)
    XCTAssertEqual(stack.redoTitle, "Compress")
    XCTAssertEqual(stack.undoTitle, "Copy")
    try stack.undo(using: ops)
    XCTAssertEqual(stack.redoTitle, "Copy")

    try stack.redo(using: ops)
    XCTAssertEqual(stack.undoTitle, "Copy")
    try stack.redo(using: ops)
    XCTAssertEqual(stack.undoTitle, "Compress")
    XCTAssertEqual(try names(), ["a.zip", "copy.txt"])
  }

  func testTrashUndoCollisionUsesKeepBoth() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let records = try ops.trash([a])
    stack.push(.trash(records))
    try sandbox.file("a.txt", bytes: 9)  // something new took the name meanwhile

    try stack.undo(using: ops)
    XCTAssertEqual(try names(), ["a 2.txt", "a.txt"])
  }

  func testCopyUndoTrashesCreatedAndRedoRestores() throws {
    let created = try sandbox.file("copy.txt", bytes: 1)
    stack.push(.copy(created: [.of(created)]))

    try stack.undo(using: ops)
    XCTAssertEqual(try names(), [])
    guard case .composite(_, let parts)? = stack.peekRedo(), case .trash? = parts.first else {
      return XCTFail("expected trash on redo stack")
    }

    try stack.redo(using: ops)
    XCTAssertEqual(try names(), ["copy.txt"])
  }

  /// Undo of a copy trashes only the items the copy made: a different item
  /// under a copy's name is someone else's work. An edited copy is still the
  /// copy, and goes.
  func testUndoOfACopyLeavesAnItemThatReplacedTheCopyAlone() throws {
    let dst = try sandbox.dir("dst")
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let created = try ops.copy([a, b], into: dst).map(CreatedRecord.of)
    try FileManager.default.removeItem(at: created[1].url)
    try sandbox.file("b.txt", bytes: 7, in: dst)  // the user's own file under the copy's name
    stack.push(.copy(created: created))

    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(let inverse, _, let failed, _)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertEqual(failed, created[1].url)
      guard case .trash(let records)? = inverse else {
        return XCTFail("\(String(describing: inverse))")
      }
      XCTAssertEqual(records.map(\.original), [created[0].url], "the real copy was trashed")
    }
    XCTAssertTrue(sandbox.exists(dst.appendingPathComponent("b.txt")), "the user's file stays")

    let c = try sandbox.file("c.txt", bytes: 1)
    let copyOfC = CreatedRecord.of(try ops.copy([c], into: dst)[0])
    try Data(repeating: 0x42, count: 9).write(to: copyOfC.url)
    guard case .trash = try UndoStack.applyInverse(of: .copy(created: [copyOfC]), using: ops)
    else { return XCTFail("expected a trash op") }
    XCTAssertFalse(sandbox.exists(copyOfC.url), "an edited copy is still the copy")
  }

  func testMoveUndoRedo() throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("m.txt", bytes: 1)
    let moved = try ops.moveItem(src, into: dest)
    stack.push(.move([MoveRecord(from: src.standardizedFileURL, to: moved)]))

    try stack.undo(using: ops)
    XCTAssertEqual(try names(), ["dest", "m.txt"])
    try stack.redo(using: ops)
    XCTAssertEqual(try names(), ["dest"])
    XCTAssertTrue(sandbox.exists(dest.appendingPathComponent("m.txt")))
  }

  func testPushClearsRedoAndAffectedDirectories() throws {
    let a = try sandbox.file("a.txt")
    let b = try ops.rename(a, to: "b.txt")
    stack.push(.rename(from: a, to: b))
    try stack.undo(using: ops)
    XCTAssertTrue(stack.canRedo)
    stack.push(.create(title: "New Folder", [.of(sandbox.root.appendingPathComponent("new"))]))
    XCTAssertFalse(stack.canRedo)
    XCTAssertEqual(
      FileOp.rename(from: a, to: b).affectedDirectories, [sandbox.root.standardizedFileURL])
    var empty = UndoStack()
    XCTAssertThrowsError(try empty.undo(using: ops))
  }

  func testAPartialUndoErrorNamesWhatFailedAndWhatWasReverted() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let target = try sandbox.dir("target")
    let moved = try ops.move([a, b], into: target)
    // Undo reverses the records back to front: b is restored first, then a fails
    // because its trashed-away source location is gone.
    try FileManager.default.removeItem(at: target.appendingPathComponent("a.txt"))

    XCTAssertThrowsError(try UndoStack.applyInverse(of: .move(moved), using: ops)) { error in
      guard case UndoError.partial(let inverse, _, let failed, _)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertEqual(failed.lastPathComponent, "a.txt")
      guard case .move(let records)? = inverse else {
        return XCTFail("\(String(describing: inverse))")
      }
      XCTAssertEqual(
        records.map { [$0.from.path, $0.to.path] },
        [[target.appendingPathComponent("b.txt").path, b.path]],
        "the inverse covers exactly what was reverted")
    }
    XCTAssertEqual(try names(), ["b.txt", "target"], "b came back; a is still missing")
  }

  /// Undo of a move takes back only the item it moved: another one put under
  /// the same name since stays where it is.
  func testUndoOfAMoveLeavesANewcomerAlone() throws {
    let src = try sandbox.dir("src")
    let dst = try sandbox.dir("dst")
    let file = try sandbox.file("a.txt", bytes: 1, in: src)
    let records = try ops.move([file], into: dst)
    let moved = try XCTUnwrap(records.first?.to)
    try FileManager.default.removeItem(at: moved)
    try sandbox.file("a.txt", bytes: 7, in: dst)  // the user's own file under that name
    stack.push(.move(records))
    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(_, _, _, let reason)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertTrue(reason.contains("changed or replaced"), reason)
    }
    XCTAssertTrue(sandbox.exists(dst.appendingPathComponent("a.txt")), "the newcomer stays")
    XCTAssertFalse(sandbox.exists(src.appendingPathComponent("a.txt")))
  }
}

/// A default-app change undone through the injected store.
final class DefaultAppUndoTests: XCTestCase {
  private final class Store: DefaultAppStore, @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var apps: [String: URL] = [:]
    func current(forType type: String) -> URL? {
      lock.lock()
      defer { lock.unlock() }
      return apps[type]
    }
    func set(_ app: URL, forType type: String) throws {
      lock.lock()
      apps[type] = app
      lock.unlock()
    }
  }

  func testUndoAndRedoSwapTheApps() throws {
    let store = Store()
    let old = URL(fileURLWithPath: "/Applications/Old.app")
    let new = URL(fileURLWithPath: "/Applications/New.app")
    try store.set(new, forType: "public.plain-text")
    var stack = UndoStack()
    stack.push(.defaultApp(title: "Change All", type: "public.plain-text", app: old))
    try stack.undo(using: FileOperations(defaultApps: store))
    XCTAssertEqual(store.current(forType: "public.plain-text"), old)
    try stack.redo(using: FileOperations(defaultApps: store))
    XCTAssertEqual(store.current(forType: "public.plain-text"), new)
    XCTAssertTrue(
      FileOp.defaultApp(title: "x", type: "t", app: old).affectedDirectories.isEmpty,
      "no listing reloads")
  }

  func testWithoutAStoreUndoFailsInsteadOfPretending() {
    var stack = UndoStack()
    stack.push(
      .defaultApp(
        title: "Change All", type: "public.plain-text", app: URL(fileURLWithPath: "/A.app")))
    XCTAssertThrowsError(try stack.undo(using: FileOperations()))
  }
}
