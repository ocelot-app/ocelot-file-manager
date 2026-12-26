import XCTest

/// A decision is made about an item in the folder the user saw. Another
/// folder at the same path does not inherit it: not for a file that has a
/// second name there (a hard link is the same entry), and not as the place
/// where the rest of a transfer lands.
final class HolderIdentityTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  private var fm: FileManager { FileManager.default }

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Moves `folder` aside and puts a new folder at its path, holding a hard
  /// link to each of `names` under the same name. Returns the old folder.
  @discardableResult
  private func swap(_ folder: URL, linking names: [String] = []) throws -> URL {
    let aside = folder.deletingLastPathComponent()
      .appendingPathComponent(folder.lastPathComponent + "-aside", isDirectory: true)
    try fm.moveItem(at: folder, to: aside)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    for name in names {
      try fm.linkItem(
        at: aside.appendingPathComponent(name), to: folder.appendingPathComponent(name))
    }
    return aside
  }

  // MARK: The fingerprint

  func testAHardLinkOfTheSameNameInAnotherFolderIsNotTheSameEntry() throws {
    let folder = try sandbox.dir("Docs")
    let file = try sandbox.file("a.txt", bytes: 3, in: folder)
    let taken = try XCTUnwrap(FSIdentity.Fingerprint.of(file))
    XCTAssertTrue(taken.stillSameEntry(at: file))
    XCTAssertTrue(taken.stillMatches(file))

    try swap(folder, linking: ["a.txt"])
    let now = try XCTUnwrap(FSIdentity.Fingerprint.of(file))
    XCTAssertEqual(now.inode, taken.inode, "the link is the same file")
    XCTAssertFalse(taken.stillSameEntry(at: file), "but not in the folder the user saw")
    XCTAssertFalse(taken.stillMatches(file))
  }

  func testAFolderRenamedAwayAndBackStillHoldsTheSameEntry() throws {
    let folder = try sandbox.dir("Docs")
    let file = try sandbox.file("a.txt", bytes: 3, in: folder)
    let taken = try XCTUnwrap(FSIdentity.Fingerprint.of(file))
    let away = sandbox.root.appendingPathComponent("Docs 2")
    try fm.moveItem(at: folder, to: away)
    XCTAssertFalse(taken.stillSameEntry(at: file), "nothing is at the path now")
    try fm.moveItem(at: away, to: folder)
    XCTAssertTrue(taken.stillSameEntry(at: file))
  }

  func testAnEntryReachedThroughALinkedFolderIsHeldByTheRealFolder() throws {
    let folder = try sandbox.dir("Docs")
    let file = try sandbox.file("a.txt", bytes: 3, in: folder)
    let door = sandbox.root.appendingPathComponent("door")
    try fm.createSymbolicLink(at: door, withDestinationURL: folder)
    let through = try XCTUnwrap(FSIdentity.Fingerprint.of(door.appendingPathComponent("a.txt")))
    XCTAssertEqual(through, FSIdentity.Fingerprint.of(file))

    // The link now leads to another folder with a link of the same file.
    let other = try sandbox.dir("Other")
    try fm.linkItem(at: file, to: other.appendingPathComponent("a.txt"))
    try fm.removeItem(at: door)
    try fm.createSymbolicLink(at: door, withDestinationURL: other)
    XCTAssertFalse(through.stillSameEntry(at: door.appendingPathComponent("a.txt")))
  }

  func testAFolderIdentityFollowsALinkAndRefusesAFile() throws {
    let folder = try sandbox.dir("Docs")
    let file = try sandbox.file("a.txt", in: folder)
    let door = sandbox.root.appendingPathComponent("door")
    try fm.createSymbolicLink(at: door, withDestinationURL: folder)
    let identity = try XCTUnwrap(FSIdentity.FolderIdentity.of(folder))
    XCTAssertEqual(FSIdentity.FolderIdentity.of(door), identity)
    XCTAssertTrue(identity.isStill(at: door))
    XCTAssertNil(FSIdentity.FolderIdentity.of(file))
    XCTAssertNil(FSIdentity.FolderIdentity.of(folder.appendingPathComponent("missing")))
  }

  // MARK: Permanent deletion

  func testANewParentCannotBorrowTheOldParentsAnswer() throws {
    let folder = try sandbox.dir("Docs")
    let file = try sandbox.file("a.txt", bytes: 3, in: folder)
    let asked = DeletionCheck.taking([file])

    try swap(folder, linking: ["a.txt"])
    let outcome = asked.sort([file])
    XCTAssertEqual(outcome.deletable, [])
    XCTAssertEqual(outcome.changed, [file])
  }

  // MARK: Undo

  func testUndoLeavesAnItemWhoseFolderWasSwapped() throws {
    let folder = try sandbox.dir("Docs")
    let file = try sandbox.file("a.txt", bytes: 3, in: folder)
    let created = CreatedRecord.of(file)
    XCTAssertNil(UndoStack.refusal(created.fingerprint, at: created.url))

    try swap(folder, linking: ["a.txt"])
    XCTAssertNotNil(UndoStack.refusal(created.fingerprint, at: created.url))
  }

  // MARK: The destination of a transfer

  /// `inbox` holds `clash.txt`; `clash.txt` and `clean.txt` arrive.
  private func transferWithAQuestion(_ kind: OperationKind) throws -> (
    plan: OperationPlan, from: URL, inbox: URL
  ) {
    let from = try sandbox.dir("from")
    let inbox = try sandbox.dir("inbox")
    try Data("new".utf8).write(to: from.appendingPathComponent("clash.txt"))
    try Data("clean".utf8).write(to: from.appendingPathComponent("clean.txt"))
    try Data("old".utf8).write(to: inbox.appendingPathComponent("clash.txt"))
    let plan = scanner.scan(
      kind: kind,
      sources: ["clash.txt", "clean.txt"].map(from.appendingPathComponent), destination: inbox)
    XCTAssertEqual(plan.steps.count, 1)
    XCTAssertEqual(plan.conflicts.count, 1)
    XCTAssertNotNil(plan.destinationIdentity)
    return (plan, from, inbox)
  }

  private func run(_ plan: OperationPlan, as resolution: Resolution) async throws
    -> CompletedRecord
  {
    let answers = Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.id, resolution) })
    return try await engine.execute(plan: plan, resolutions: answers, mergePolicy: .skip) { _ in }
  }

  func testAMoveWaitingForAnAnswerSendsNothingIntoAFolderPutInItsPlace() async throws {
    let (plan, from, inbox) = try transferWithAQuestion(.move)
    let aside = try swap(inbox)

    let record = try await run(plan, as: .replace)
    XCTAssertEqual(treeSnapshot(inbox), [], "the new folder is not the one chosen")
    XCTAssertEqual(treeSnapshot(from), ["clash.txt", "clean.txt"], "nothing left its place")
    XCTAssertEqual(treeSnapshot(aside), ["clash.txt"])
    XCTAssertEqual(treeSnapshot(sandbox.trash), [])
    XCTAssertEqual(
      record.failures.map(\.source.lastPathComponent).sorted(), ["clash.txt", "clean.txt"])
    XCTAssertEqual(
      Set(record.failures.map(\.reason)),
      [OperationEngineError.destinationChanged.localizedDescription])
    XCTAssertNil(record.undoOperation)
  }

  func testEveryAnswerIsRefusedForASwappedFolderAndSkipStaysASkip() async throws {
    for resolution in [Resolution.replace, .keepBoth] {
      let (plan, from, inbox) = try transferWithAQuestion(.copy)
      try swap(inbox, linking: ["clash.txt"])
      let record = try await run(plan, as: resolution)
      XCTAssertEqual(treeSnapshot(inbox), ["clash.txt"], "\(resolution): only the link put there")
      XCTAssertEqual(record.failures.count, 2, "\(resolution)")
      XCTAssertEqual(treeSnapshot(sandbox.trash), [], "\(resolution)")
      XCTAssertEqual(treeSnapshot(from), ["clash.txt", "clean.txt"])
      sandbox.tearDown()
      sandbox = try Sandbox()
    }
    let (plan, _, inbox) = try transferWithAQuestion(.copy)
    try swap(inbox)
    let record = try await run(plan, as: .skip)
    XCTAssertEqual(record.skipped.map(\.lastPathComponent), ["clash.txt"])
    XCTAssertEqual(record.failures.map(\.source.lastPathComponent), ["clean.txt"])
  }

  func testNothingGoesThroughALinkPutInTheDestinationsPlace() async throws {
    let (plan, from, inbox) = try transferWithAQuestion(.move)
    let elsewhere = try sandbox.dir("elsewhere")
    try fm.moveItem(at: inbox, to: sandbox.root.appendingPathComponent("inbox-aside"))
    try fm.createSymbolicLink(at: inbox, withDestinationURL: elsewhere)

    let record = try await run(plan, as: .keepBoth)
    XCTAssertEqual(treeSnapshot(elsewhere), [], "the link leads to a folder nobody chose")
    XCTAssertEqual(treeSnapshot(from), ["clash.txt", "clean.txt"])
    XCTAssertEqual(record.failures.count, 2)
  }

  func testADestinationEnteredThroughALinkStillTakesTheTransfer() async throws {
    let from = try sandbox.dir("from")
    let real = try sandbox.dir("real")
    let door = sandbox.root.appendingPathComponent("door")
    try fm.createSymbolicLink(at: door, withDestinationURL: real)
    let file = try sandbox.file("a.txt", bytes: 3, in: from)
    let plan = scanner.scan(kind: .move, sources: [file], destination: door)

    let record = try await run(plan, as: .skip)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(treeSnapshot(real), ["a.txt"])
  }

  func testADestinationThatOnlyGotNewItemsStillTakesTheTransfer() async throws {
    let (plan, from, inbox) = try transferWithAQuestion(.move)
    try sandbox.file("arrived-meanwhile.txt", in: inbox)

    let record = try await run(plan, as: .replace)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(treeSnapshot(from), [])
    XCTAssertEqual(treeSnapshot(inbox), ["arrived-meanwhile.txt", "clash.txt", "clean.txt"])
  }

  func testThePlanOfTheWaitingReplacesKeepsTheFolderItWasMadeFor() throws {
    let (plan, _, inbox) = try transferWithAQuestion(.copy)
    let waiting = plan.replacing(plan.conflicts)
    XCTAssertEqual(waiting.destinationIdentity, FSIdentity.FolderIdentity.of(inbox))
  }

  func testAPlanBuiltWithoutAScanRunsAsBefore() async throws {
    let from = try sandbox.dir("from")
    let inbox = try sandbox.dir("inbox")
    let file = try sandbox.file("a.txt", bytes: 3, in: from)
    let plan = OperationPlan(
      kind: .copy, destination: inbox,
      steps: [
        TransferStep(
          source: file, destination: inbox.appendingPathComponent("a.txt"), isDirectory: false,
          sameVolume: true, autoKeepBoth: false)
      ],
      conflicts: [], rejected: [], totalItems: 1)
    XCTAssertNil(plan.destinationIdentity)
    let record = try await run(plan, as: .skip)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(treeSnapshot(inbox), ["a.txt"])
  }
}
