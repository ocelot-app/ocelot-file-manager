import XCTest

@MainActor
final class OperationsAndUndoTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Enough files that a copy is still running when the test looks at it
  /// (it polls every 20 ms; this many take a few hundred), and no more: the
  /// files are the test's stopwatch, not its subject.
  private static let manyFiles = 1_500

  func testCancelFromTheStatusBarReachesARunningCopy() async throws {
    let source = try harness.dir("big")
    for index in 0..<Self.manyFiles { try harness.file("f\(index).txt", in: source) }
    let destination = try harness.dir("dst")
    let center = harness.operations
    Task {
      _ = await waitUntil { center.isRunning && center.progress.done > 3 }
      center.cancel()
    }
    let record = await center.run(kind: .copy, sources: [source], destination: destination)
    let copied = try FileManager.default.contentsOfDirectory(
      atPath: destination.appendingPathComponent("big").path
    ).count
    XCTAssertEqual(record?.cancelled, true, "the engine saw the cancellation")
    XCTAssertLessThan(copied, Self.manyFiles)
    XCTAssertTrue(harness.undo.canUndo, "the partial copy is undoable")
  }

  func testConflictDecisionIsAppliedOnlyOnce() async throws {
    let file = try harness.file("f.txt")
    let destination = try harness.dir("dst")
    try harness.file("f.txt", in: destination, bytes: 9)
    let center = harness.operations
    Task {
      _ = await waitUntil { center.pending != nil }
      let pending = center.pending
      pending?.decide(.proceed(resolutions: [:], mergePolicy: .skip))
      pending?.decide(.cancel)  // a second sheet (second window) answering late
    }
    let record = await center.run(kind: .copy, sources: [file], destination: destination)
    XCTAssertNotNil(
      record, "the first decision (proceed) won; the late cancel was ignored and did not crash")
  }

  func testDismissingTheConflictSheetWithoutAnAnswerFreesTheCenter() async throws {
    let file = try harness.file("f.txt")
    let destination = try harness.dir("dst")
    try harness.file("f.txt", in: destination, bytes: 9)
    let center = harness.operations
    Task {
      _ = await waitUntil { center.pending != nil }
      center.dismissPending()  // the sheet's binding went nil: window closed, no button pressed
    }
    let record = await center.run(kind: .copy, sources: [file], destination: destination)
    XCTAssertNil(record, "dismissal is a cancel")
    XCTAssertFalse(center.isRunning, "and the center is free again")
    XCTAssertNil(center.pending)
    let free = try harness.file("g.txt")
    let next = await center.run(kind: .copy, sources: [free], destination: destination)
    XCTAssertNotNil(next, "the next operation is not refused")
  }

  /// Two mutators never run at once: while a copy runs, Undo is off and does nothing.
  func testUndoWaitsWhileAnOperationRuns() async throws {
    let earlier = try harness.file("earlier.txt")
    let renamed = try FileOperations().rename(earlier, to: "later.txt")
    harness.undo.register(.rename(from: earlier, to: renamed))
    XCTAssertTrue(harness.undo.canUndo)
    let source = try harness.dir("big")
    for index in 0..<Self.manyFiles { try harness.file("f\(index).txt", in: source) }
    let destination = try harness.dir("dst")
    let center = harness.operations
    let undo = harness.undo
    let observed = Task { @MainActor () -> (Bool, Bool, Bool) in
      let running = await waitUntil { center.isRunning && center.progress.done > 3 }
      let blocked = !undo.canUndo
      await undo.undo()  // refused: the copy is still running
      return (running, blocked, FileManager.default.fileExists(atPath: renamed.path))
    }
    _ = await center.run(kind: .copy, sources: [source], destination: destination)
    let (running, blocked, stillRenamed) = await observed.value
    XCTAssertTrue(running)
    XCTAssertTrue(blocked, "Undo is off while the copy runs")
    XCTAssertTrue(stillRenamed, "and did nothing")
    XCTAssertTrue(undo.canUndo, "free again afterwards")
  }

  /// The undo of a move to another volume copies: it takes the slot and
  /// shows its bar like any transfer. The harness has one volume, so its
  /// volume check says "another".
  private func undoAcrossVolumes() -> (AppUndo, OperationCenter) {
    var operations = FileOperations()
    operations.isSameVolume = { _, _ in false }
    let undo = AppUndo(operations: operations)
    return (undo, OperationCenter(undo: undo))
  }

  private func movedAlbum(files: Int) throws -> MoveRecord {
    let album = try harness.dir("Album")
    for index in 0..<files { try harness.file("f\(index).txt", in: album) }
    return try XCTUnwrap(FileOperations().move([album], into: try harness.dir("dst")).first)
  }

  func testAnUndoToAnotherVolumeRunsAsATransfer() async throws {
    let record = try movedAlbum(files: Self.manyFiles)
    let (undo, center) = undoAcrossVolumes()
    undo.register(.move([record]))
    let watched = Task { @MainActor () -> (Bool, String) in
      let running = await waitUntil { center.isRunning && center.progress.done > 3 }
      return (running, center.progressText)
    }
    await undo.undo()
    let (running, text) = await watched.value
    XCTAssertTrue(running, "in the status bar while it copies")
    XCTAssertTrue(text.hasPrefix("Undo Move"), text)
    XCTAssertFalse(center.isRunning)
    XCTAssertNil(undo.lastError)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: record.from.path).count, Self.manyFiles)
    XCTAssertFalse(FileManager.default.fileExists(atPath: record.to.path))
    XCTAssertTrue(undo.canRedo)
  }

  func testCancellingAnUndoToAnotherVolumeKeepsTheStep() async throws {
    let record = try movedAlbum(files: Self.manyFiles)
    let (undo, center) = undoAcrossVolumes()
    undo.register(.move([record]))
    Task { @MainActor in
      _ = await waitUntil(.seconds(5)) { center.isRunning && center.progress.done > 3 }
      center.cancel()
    }
    await undo.undo()
    XCTAssertTrue(undo.lastError?.contains("cancelled") ?? false, undo.lastError ?? "")
    XCTAssertTrue(undo.canUndo, "the step stays to be undone")
    XCTAssertFalse(undo.canRedo)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: record.to.path).count, Self.manyFiles,
      "the original is whole")
    XCTAssertFalse(FileManager.default.fileExists(atPath: record.from.path), "no partial copy")
  }

  /// Selecting a folder and a file inside it (search results) and trashing:
  /// one Trash record, no "could not move" alert for the file, one Undo.
  func testTrashingAFolderAndAnItemInsideItIsOneStep() async throws {
    let folder = try harness.dir("Album")
    let inner = try harness.file("a.txt", in: folder)
    let pane = await harness.pane()
    let trashed = await pane.moveToTrash([inner, folder])
    XCTAssertEqual(trashed, [folder.standardizedFileURL])
    XCTAssertNil(pane.alertMessage)
    guard case .trash? = harness.undo.stack.peekUndo() else { return XCTFail("one trash op") }
    await harness.undo.undo()
    XCTAssertTrue(FileManager.default.fileExists(atPath: inner.path), "back with its folder")
  }

  func testPartialUndoKeepsTheStackTruthful() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let target = try harness.dir("target")
    let moved = try FileOperations().move([a, b], into: target)
    harness.undo.register(.move(moved))
    try FileManager.default.removeItem(at: target.appendingPathComponent("a.txt"))

    await harness.undo.undo()
    XCTAssertTrue(
      harness.undo.lastError?.contains("fully") ?? false,
      "the user learns which item could not come back")
    XCTAssertFalse(harness.undo.canUndo, "the op is not left on the stack to fail forever")
    guard case .move(let back)? = harness.undo.stack.peekRedo() else {
      return XCTFail("redo holds the partial inverse")
    }
    XCTAssertEqual(back.map(\.to.lastPathComponent), ["b.txt"])
  }

  /// An undo that could do nothing (the Trash was emptied) must not put the
  /// step on Redo: "Redo Move to Trash" would then restore, not trash.
  func testAnUndoThatDidNothingLeavesNothingToRedo() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    let trashed = await pane.moveToTrash([file])
    XCTAssertEqual(trashed.count, 1)
    guard case .trash(let records)? = harness.undo.stack.peekUndo() else {
      return XCTFail("a trash op")
    }
    for record in records { try FileManager.default.removeItem(at: record.trashed) }

    await harness.undo.undo()
    XCTAssertNotNil(harness.undo.lastError)
    XCTAssertFalse(harness.undo.canRedo, "nothing was undone")
    XCTAssertFalse(harness.undo.canUndo, "and the step that cannot be undone is gone")
  }

  func testTheEditMenuNamesACompressAsCompress() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.selection = [file.path]
    pane.compressSelection()
    let compressed = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(compressed)
    XCTAssertEqual(harness.undo.undoMenuTitle, "Undo Compress")

    await harness.undo.undo()
    XCTAssertEqual(harness.undo.redoMenuTitle, "Redo Compress")
  }

  func testRedoAfterUndoingATrashNamesTheTrash() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    _ = await pane.moveToTrash([file])
    await harness.undo.undo()
    XCTAssertEqual(harness.undo.redoMenuTitle, "Redo Move to Trash")
    await harness.undo.redo()
    XCTAssertEqual(harness.undo.undoMenuTitle, "Undo Move to Trash")
  }
}

/// Undoing a new folder: deleted without a word while empty; once it holds a
/// file it goes to the Trash and the window says so.
@MainActor
final class UndoNewFolderNoticeTests: XCTestCase {
  var harness: PaneHarness!
  var notices: [String] = []

  override func setUpWithError() throws {
    harness = try PaneHarness()
    harness.undo.onNotice = { [unowned self] in self.notices.append($0) }
  }
  override func tearDown() { harness.tearDown() }

  private func newFolder(in pane: PaneModel) async throws -> URL {
    let folder = harness.root.appendingPathComponent("untitled folder")
    pane.createNewFolder()
    let made = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(made)
    return folder
  }

  func testAnEmptyNewFolderGoesQuietly() async throws {
    let pane = await harness.pane()
    let folder = try await newFolder(in: pane)
    await harness.undo.undo()
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    XCTAssertEqual(notices, [])
    XCTAssertFalse(harness.undo.canRedo)
  }

  func testAFilledNewFolderGoesToTheTrashWithANote() async throws {
    let pane = await harness.pane()
    let folder = try await newFolder(in: pane)
    try harness.file("notes.txt", in: folder)
    await harness.undo.undo()
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    XCTAssertEqual(notices, [String(localized: "“untitled folder” was moved to the Trash.")])
    XCTAssertTrue(harness.undo.canRedo, "back from the Trash with Redo")
  }
}
