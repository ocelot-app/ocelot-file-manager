import XCTest

/// Replace never leaves the place empty: the item there stays until the
/// arriving one is whole, and a Replace that fails or is cancelled leaves it
/// exactly as it was, not in the Trash and not deleted.
final class ReplaceSafetyTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  let ops = FileOperations()
  private var fm: FileManager { FileManager.default }

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() {
    unlock(under: sandbox.root)
    sandbox.tearDown()
  }

  /// The sandbox cannot be removed while something in it is locked or read-only.
  private func unlock(under root: URL) {
    guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
    for case let url as URL in walk {
      chflags(url.path, 0)
      chmod(url.path, 0o755)
    }
  }

  private func text(_ string: String, at url: URL) throws {
    try Data(string.utf8).write(to: url)
  }

  private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

  private func names(in folder: URL) throws -> [String] {
    try fm.contentsOfDirectory(atPath: folder.path).sorted()
  }

  private func trashed() -> [String] {
    ((try? fm.contentsOfDirectory(atPath: sandbox.trash.path)) ?? []).sorted()
  }

  /// `old` in `dest` and an arriving item of the same name in `from`.
  private func pair(_ name: String = "x.txt") throws -> (source: URL, old: URL, dest: URL) {
    let dest = try sandbox.dir("dest")
    let old = dest.appendingPathComponent(name)
    try text("old", at: old)
    let source = try sandbox.dir("from").appendingPathComponent(name)
    try text("new", at: source)
    return (source, old, dest)
  }

  private func replace(
    _ kind: OperationKind, _ source: URL, into dest: URL, otherVolume: Bool = false,
    agreed: Bool = false, progress: @escaping @Sendable (OperationProgress) -> Void = { _ in }
  ) async throws -> CompletedRecord {
    var plan = scanner.scan(kind: kind, sources: [source], destination: dest)
    if otherVolume { plan = Self.onOtherVolume(plan) }
    let conflict = try XCTUnwrap(plan.conflicts.first)
    return try await engine.execute(
      plan: plan, resolutions: [conflict.id: .replace], mergePolicy: .skip,
      replacesWithoutTrash: agreed, progress: progress)
  }

  /// The plan as the scanner writes it for a destination on another volume:
  /// the temp folder serves, as in `OperationEngineCrossVolumeTests`.
  private static func onOtherVolume(_ plan: OperationPlan) -> OperationPlan {
    let conflicts = plan.conflicts.map { conflict in
      Conflict(
        source: conflict.source, destination: conflict.destination,
        incomingIsDirectory: conflict.incomingIsDirectory,
        existingIsDirectory: conflict.existingIsDirectory, sameVolume: false,
        existingSize: conflict.existingSize, existingModified: conflict.existingModified,
        incomingSize: conflict.incomingSize, incomingModified: conflict.incomingModified,
        existingHoldsSource: conflict.existingHoldsSource,
        existingFingerprint: conflict.existingFingerprint,
        sourceFingerprint: conflict.sourceFingerprint)
    }
    return OperationPlan(
      kind: plan.kind, destination: plan.destination, steps: plan.steps, conflicts: conflicts,
      rejected: plan.rejected, totalItems: plan.totalItems)
  }

  // MARK: A copy that fails

  func testACopyThatFailsLeavesTheReplacedFileInPlace() async throws {
    let (source, old, dest) = try pair()
    let identity = FSIdentity.Fingerprint.of(old)
    chmod(source.path, 0)

    let record = try await replace(.copy, source, into: dest)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(read(old), "old")
    XCTAssertEqual(FSIdentity.Fingerprint.of(old), identity, "never moved, not a copy of it")
    XCTAssertEqual(trashed(), [], "it did not go to the Trash for nothing")
    XCTAssertEqual(record.trashed, [])
    XCTAssertNil(record.undoOperation, "nothing happened, so there is nothing to undo")
    XCTAssertEqual(try names(in: dest), ["x.txt"], "no hidden copy is left")
  }

  func testAFolderCopyThatFailsHalfwayLeavesTheReplacedFolderWhole() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    try text("precious", at: old.appendingPathComponent("precious.txt"))
    let source = try sandbox.dir("Album", in: try sandbox.dir("from"))
    try text("a", at: source.appendingPathComponent("a.txt"))
    try text("z", at: source.appendingPathComponent("z.txt"))
    chmod(source.appendingPathComponent("z.txt").path, 0)

    let record = try await replace(.copy, source, into: dest)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/precious.txt"])
    XCTAssertEqual(trashed(), [])
    XCTAssertNil(record.undoOperation)
  }

  func testACopyToAnotherVolumeThatFailsKeepsBothTheOriginalAndTheReplacedFolder() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    try text("precious", at: old.appendingPathComponent("precious.txt"))
    let from = try sandbox.dir("from")
    let source = try sandbox.dir("Album", in: from)
    try text("a", at: source.appendingPathComponent("a.txt"))
    try text("z", at: source.appendingPathComponent("z.txt"))
    chmod(source.appendingPathComponent("z.txt").path, 0)

    let record = try await replace(.move, source, into: dest, otherVolume: true)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/precious.txt"])
    XCTAssertEqual(treeSnapshot(from), ["Album", "Album/a.txt", "Album/z.txt"])
    XCTAssertEqual(trashed(), [])
    XCTAssertTrue(record.moved.isEmpty)
  }

  // MARK: Cancel

  func testACancelledCopyLeavesTheReplacedFolderInPlace() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    try text("precious", at: old.appendingPathComponent("precious.txt"))
    let source = try sandbox.dir("Album", in: try sandbox.dir("from"))
    for index in 0..<6 { try sandbox.file("f\(index).txt", bytes: 1, in: source) }
    let plan = scanner.scan(kind: .copy, sources: [source], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let engine = self.engine

    let task = Task {
      try await engine.execute(
        plan: plan, resolutions: [conflict.id: .replace], mergePolicy: .skip
      ) { progress in
        if progress.done >= 3 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    let record = try await task.value
    XCTAssertTrue(record.cancelled)
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/precious.txt"])
    XCTAssertEqual(trashed(), [])
    XCTAssertNil(record.undoOperation, "the partial copy is gone, the folder never left")
  }

  // MARK: The swap

  func testAReplaceIsATrashThenAnArrivalAndUndoRestoresBoth() async throws {
    let (source, old, dest) = try pair()
    let before = treeSnapshot(sandbox.root)

    let record = try await replace(.copy, source, into: dest)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(read(old), "new")
    XCTAssertEqual(try names(in: dest), ["x.txt"], "the hidden name is gone")
    XCTAssertEqual(record.created.map(\.url), [old])
    XCTAssertEqual(record.trashed.map(\.original), [old])
    guard case .composite(_, let steps)? = record.undoOperation, steps.count == 2,
      case .trash = steps[0], case .copy = steps[1]
    else { return XCTFail("the Trash comes before the arrival: Undo walks backwards") }

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(treeSnapshot(sandbox.root), before)
    XCTAssertEqual(read(old), "old")
    try stack.redo(using: ops)
    XCTAssertEqual(read(old), "new")
  }

  func testAMoveFromAnotherVolumeReplacesAndRemovesTheOriginal() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    try text("precious", at: old.appendingPathComponent("precious.txt"))
    let from = try sandbox.dir("from")
    let source = try sandbox.dir("Album", in: from)
    try text("a", at: source.appendingPathComponent("a.txt"))
    let before = treeSnapshot(sandbox.root)

    let record = try await replace(.move, source, into: dest, otherVolume: true)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/a.txt"], "replaced, never merged")
    XCTAssertEqual(treeSnapshot(from), [], "the original went once its copy had the name")
    XCTAssertEqual(record.moved.map(\.to), [old])
    XCTAssertEqual(record.created, [], "the copy is the moved item")
    XCTAssertEqual(trashed(), ["Album"])

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(treeSnapshot(sandbox.root), before)
  }

  /// The copy takes minutes; another folder takes the name meanwhile. That
  /// one was never shown in the sheet.
  func testAnItemSwappedWhileTheCopyRanIsNotReplaced() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    let source = try sandbox.dir("Album", in: try sandbox.dir("from"))
    for index in 0..<4 { try sandbox.file("f\(index).txt", bytes: 1, in: source) }
    let swapped = LockedList<Bool>()

    let record = try await replace(.copy, source, into: dest) { progress in
      guard swapped.items.isEmpty, progress.done >= 2 else { return }
      swapped.append(true)
      // Another folder under the name: the one the sheet showed is elsewhere.
      let fm = FileManager.default
      try? fm.moveItem(at: old, to: dest.appendingPathComponent("Album kept"))
      try? fm.createDirectory(at: old, withIntermediateDirectories: false)
      try? Data("newcomer".utf8).write(to: old.appendingPathComponent("theirs.txt"))
    }
    XCTAssertEqual(swapped.items, [true])
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album kept", "Album/theirs.txt"])
    XCTAssertEqual(trashed(), [])
  }

  // MARK: A move within the volume

  func testAMoveThatFailsPutsTheReplacedItemBack() async throws {
    let (source, old, dest) = try pair()
    let identity = FSIdentity.Fingerprint.of(old)
    // An item cannot leave a folder that takes no changes: the rename fails
    // after the item in place was set aside.
    chmod(source.deletingLastPathComponent().path, 0o555)

    let record = try await replace(.move, source, into: dest)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(read(old), "old")
    XCTAssertEqual(FSIdentity.Fingerprint.of(old), identity, "the same item came back")
    XCTAssertEqual(trashed(), [])
    XCTAssertEqual(record.trashed, [], "Undo has nothing to bring back")
    XCTAssertNil(record.undoOperation)
    XCTAssertEqual(read(source), "new")
  }

  // MARK: No Trash

  func testWithoutATrashAFailedCopyKeepsTheItemTheUserAgreedToDelete() async throws {
    let (source, old, dest) = try pair()
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [old.path])
    chmod(source.path, 0)

    let record = try await replace(.copy, source, into: dest, agreed: true)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(read(old), "old", "the yes was to a Replace, not to losing both")
    XCTAssertEqual(try names(in: dest), ["x.txt"])
  }

  func testWithoutATrashAFailedMovePutsTheParkedItemBack() async throws {
    let (source, old, dest) = try pair()
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [old.path])
    chmod(source.deletingLastPathComponent().path, 0o555)

    let record = try await replace(.move, source, into: dest, agreed: true)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(read(old), "old")
    XCTAssertEqual(try names(in: dest), ["x.txt"], "not left under its hidden name")
  }

  func testWithoutATrashTheItemIsDeletedOnceTheNewOneArrived() async throws {
    let (source, old, dest) = try pair()
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [old.path])

    let asked = try await replace(.copy, source, into: dest)
    XCTAssertEqual(asked.awaitingPermanentReplace.count, 1)
    XCTAssertEqual(try names(in: dest), ["x.txt"], "nothing was copied before the answer")
    XCTAssertEqual(read(old), "old")

    let record = try await replace(.copy, source, into: dest, agreed: true)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(read(old), "new")
    XCTAssertEqual(try names(in: dest), ["x.txt"], "the parked item is gone, not hidden")
    XCTAssertEqual(trashed(), [])
  }

  // MARK: Merge with the Replace policy

  func testAMergeThatCannotCopyAFileKeepsTheOneItWouldReplace() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    try text("old", at: old.appendingPathComponent("a.txt"))
    let source = try sandbox.dir("Album", in: try sandbox.dir("from"))
    try text("new", at: source.appendingPathComponent("a.txt"))
    chmod(source.appendingPathComponent("a.txt").path, 0)
    let plan = scanner.scan(kind: .copy, sources: [source], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)

    let record = try await engine.execute(
      plan: plan, resolutions: [conflict.id: .merge], mergePolicy: .replace
    ) { _ in }
    XCTAssertEqual(record.failures.count, 1)
    XCTAssertEqual(read(old.appendingPathComponent("a.txt")), "old")
    XCTAssertEqual(try names(in: old), ["a.txt"])
    XCTAssertEqual(trashed(), [])
  }

  // MARK: A locked item is copied straight to its name

  func testALockedItemStillReplacesAndTheOldOneIsInTheTrash() async throws {
    let (source, old, dest) = try pair()
    XCTAssertEqual(chflags(source.path, UInt32(UF_IMMUTABLE)), 0)

    let record = try await replace(.copy, source, into: dest)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(read(old), "new")
    XCTAssertEqual(trashed(), ["x.txt"])
    XCTAssertEqual(try names(in: dest), ["x.txt"])
  }

  /// Copied straight to its name, the old item already in the Trash: a copy
  /// that stops halfway holds the name, so the old item waits for Undo.
  func testALockedFolderThatFailsHalfwayLeavesTheOldOneToUndo() async throws {
    let (source, dest) = try lockedFolderThatCannotBeCopiedWhole()

    let record = try await replace(.copy, source, into: dest)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(try names(in: dest), ["Album"])
    XCTAssertFalse(treeSnapshot(dest).contains("Album/z.txt"), "the copy is not whole")
    XCTAssertEqual(trashed(), ["Album"], "the old one is not lost")

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/precious.txt"])
  }

  /// The same without a Trash: the old item stays beside the half-made one,
  /// in sight, and the report names it.
  func testWithoutATrashALockedFolderThatFailsKeepsTheOldOneInSight() async throws {
    let (source, dest) = try lockedFolderThatCannotBeCopiedWhole()
    FileOperations.trashLocation = .folderRefusing(
      sandbox.trash, refused: [dest.appendingPathComponent("Album").path])

    let record = try await replace(.copy, source, into: dest, agreed: true)
    XCTAssertEqual(try names(in: dest), ["Album", "Album 2"])
    XCTAssertTrue(treeSnapshot(dest).contains("Album 2/precious.txt"))
    XCTAssertTrue(record.failures.contains { $0.reason.contains("Album 2") }, "\(record.failures)")
  }

  /// `z.txt` cannot be read. The disk decides whether `a.txt` is copied first.
  private func lockedFolderThatCannotBeCopiedWhole() throws -> (source: URL, dest: URL) {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.dir("Album", in: dest)
    try text("precious", at: old.appendingPathComponent("precious.txt"))
    let source = try sandbox.dir("Album", in: try sandbox.dir("from"))
    try text("a", at: source.appendingPathComponent("a.txt"))
    try text("z", at: source.appendingPathComponent("z.txt"))
    chmod(source.appendingPathComponent("z.txt").path, 0)
    XCTAssertEqual(chflags(source.path, UInt32(UF_IMMUTABLE)), 0)
    return (source, dest)
  }

  // MARK: A folder that takes items but cannot be read

  func testInAWriteOnlyFolderAFailedCopyBringsTheOldItemBack() async throws {
    let (source, old, dest) = try pair()
    let identity = FSIdentity.Fingerprint.of(old)
    chmod(source.path, 0)
    chmod(dest.path, 0o333)

    let record = try await replace(.copy, source, into: dest)
    chmod(dest.path, 0o755)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(read(old), "old")
    XCTAssertEqual(FSIdentity.Fingerprint.of(old), identity, "the same item came back")
    XCTAssertEqual(try names(in: dest), ["x.txt"])
    XCTAssertEqual(trashed(), [])
  }

  func testInAWriteOnlyFolderTheNewItemArrivesAndTheOldOneIsInTheTrash() async throws {
    let (source, old, dest) = try pair()
    chmod(dest.path, 0o333)

    let record = try await replace(.copy, source, into: dest)
    chmod(dest.path, 0o755)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(read(old), "new")
    XCTAssertEqual(trashed(), ["x.txt"])
  }

  // MARK: No room

  func testATrashWithoutRoomKeepsTheOldItemAndDropsTheCopy() async throws {
    let (source, old, dest) = try pair()
    let identity = FSIdentity.Fingerprint.of(old)
    FileOperations.trashLocation = .folderFull(sandbox.trash, refused: [old.path])

    let record = try await replace(.copy, source, into: dest)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(record.awaitingPermanentReplace, [], "no room is not no Trash")
    XCTAssertEqual(FSIdentity.Fingerprint.of(old), identity)
    XCTAssertEqual(try names(in: dest), ["x.txt"], "no hidden copy is left")
    XCTAssertNil(record.undoOperation)
  }

  /// A yes to deleting for good is for a volume without a Trash, not for a
  /// full one.
  func testATrashWithoutRoomDeletesNothingEvenAfterAYes() async throws {
    let (source, old, dest) = try pair()
    FileOperations.trashLocation = .folderFull(sandbox.trash, refused: [old.path])

    let record = try await replace(.copy, source, into: dest, agreed: true)
    XCTAssertEqual(record.failures.map(\.source), [source])
    XCTAssertEqual(read(old), "old")
    XCTAssertEqual(try names(in: dest), ["x.txt"])
  }

  /// The copy is made under a hidden name; the user knows only the real one.
  func testAFailureNamesTheItemAndNeverItsHiddenCopy() {
    let target = sandbox.root.appendingPathComponent("Album")
    let staging = sandbox.root.appendingPathComponent(StagingLedger.stagingName())
    func named(_ path: String) -> String? {
      let full = CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: path])
      let shown = OperationEngine.naming(target, for: staging, in: full) as NSError
      XCTAssertEqual(shown.code, NSFileWriteOutOfSpaceError)
      XCTAssertFalse(shown.localizedDescription.contains(".partial"), shown.localizedDescription)
      return shown.userInfo[NSFilePathErrorKey] as? String
    }
    XCTAssertEqual(named(staging.path), target.path)
    XCTAssertEqual(named(staging.path + "/a.txt"), target.path + "/a.txt")
    XCTAssertEqual(named("/elsewhere/b.txt"), "/elsewhere/b.txt")
  }
}
