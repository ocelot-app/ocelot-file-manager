import XCTest

/// Batch renames carried out by the OperationEngine in a temp folder, and
/// their one Undo step.
final class BatchRenameRunTests: XCTestCase {
  private var sandbox: Sandbox!
  private let engine = OperationEngine()
  private let operations = FileOperations()

  override func setUpWithError() throws {
    sandbox = try Sandbox()
  }

  override func tearDown() {
    sandbox.tearDown()
  }

  private func item(_ url: URL, kind: BatchRenameItem.Kind = .file) -> BatchRenameItem {
    BatchRenameItem(url: url, kind: kind)
  }

  private func plan(_ items: [BatchRenameItem], _ rule: BatchRenameRule) -> BatchRenamePlan {
    let folders = BatchRenameFolders.read(Set(items.map(\.parentPath)))
    return BatchRenamePlanner.plan(items, rules: [rule], folders: folders, date: Date())
  }

  private func listing() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
  }

  private func contents(_ name: String) throws -> String {
    try String(contentsOf: sandbox.root.appendingPathComponent(name), encoding: .utf8)
  }

  private func write(_ text: String, to name: String) throws -> URL {
    let url = sandbox.root.appendingPathComponent(name)
    try text.write(to: url, atomically: false, encoding: .utf8)
    return url
  }

  private func undo(_ record: BatchRenameRecord) throws {
    let op = try XCTUnwrap(record.undoOperation)
    XCTAssertEqual(op.title, "Batch Rename")
    _ = try UndoStack.applyInverse(of: op, using: operations)
  }

  private let swap = BatchRenameRule.replaceText(
    find: #"(\d)-(\d)"#, replacement: "$2-$1", isRegularExpression: true)

  func testASwapMovesTheContentsAndLeavesNoTemporaryName() async throws {
    let first = try write("first", to: "1-2.txt")
    let second = try write("second", to: "2-1.txt")
    let plan = plan([item(first), item(second)], swap)
    XCTAssertTrue(plan.canRun)

    let record = await engine.execute(plan) { _ in }
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(try contents("2-1.txt"), "first")
    XCTAssertEqual(try contents("1-2.txt"), "second")
    XCTAssertEqual(try listing(), ["1-2.txt", "2-1.txt"], "no .ocelot-renaming left")
    XCTAssertEqual(record.locations.map(\.lastPathComponent), ["2-1.txt", "1-2.txt"])

    try undo(record)
    XCTAssertEqual(try contents("1-2.txt"), "first")
    XCTAssertEqual(try contents("2-1.txt"), "second")
    XCTAssertEqual(try listing(), ["1-2.txt", "2-1.txt"])
  }

  func testAChainAndACycleOfThreeRenameWithoutAnError() async throws {
    let urls = try ["File 1.txt", "File 2.txt", "File 3.txt"].map { try write($0, to: $0) }
    let shift = BatchRenameRule.format(
      .nameAndIndex, text: "File", position: .afterName, startNumber: 2)
    let chain = await engine.execute(plan(urls.map { item($0) }, shift)) { _ in }
    XCTAssertEqual(chain.failures, [])
    XCTAssertEqual(try listing(), ["File 2.txt", "File 3.txt", "File 4.txt"])
    XCTAssertEqual(try contents("File 4.txt"), "File 3.txt")

    let current = ["File 4.txt", "File 2.txt", "File 3.txt"].map {
      sandbox.root.appendingPathComponent($0)
    }
    let cycle = await engine.execute(plan(current.map { item($0) }, shift)) { _ in }
    XCTAssertEqual(cycle.failures, [])
    XCTAssertEqual(try listing(), ["File 2.txt", "File 3.txt", "File 4.txt"])
    XCTAssertEqual(try contents("File 2.txt"), "File 3.txt", "the old File 4.txt")
    XCTAssertEqual(try contents("File 3.txt"), "File 1.txt", "the old File 2.txt")
    XCTAssertEqual(try contents("File 4.txt"), "File 2.txt", "the old File 3.txt")
  }

  func testACaseOnlyRenameRenamesInPlace() async throws {
    let url = try write("x", to: "notes.txt")
    let other = try write("y", to: "todo.txt")
    let record = await engine.execute(
      plan([item(url), item(other)], .changeCase(.uppercase))
    ) { _ in }
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(try listing(), ["NOTES.txt", "TODO.txt"])
    try undo(record)
    XCTAssertEqual(try listing(), ["notes.txt", "todo.txt"])
  }

  func testALinkIsRenamedAsALinkNeverItsTarget() async throws {
    let target = try write("data", to: "target.txt")
    let link = sandbox.root.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let other = try write("o", to: "other.txt")
    let record = await engine.execute(
      plan(
        [item(link), item(other)],
        .addText("-renamed", position: .afterName))
    ) { _ in }
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(try listing(), ["link-renamed.txt", "other-renamed.txt", "target.txt"])
    let renamed = sandbox.root.appendingPathComponent("link-renamed.txt")
    let values = try renamed.resourceValues(forKeys: [.isSymbolicLinkKey])
    XCTAssertEqual(values.isSymbolicLink, true)
    XCTAssertEqual(try contents("target.txt"), "data")
  }

  func testAVanishedItemIsReportedAndTheRestContinue() async throws {
    let gone = try write("a", to: "a.txt")
    let kept = try write("b", to: "b.txt")
    let plan = plan([item(gone), item(kept)], .addText("-x", position: .afterName))
    try FileManager.default.removeItem(at: gone)

    let record = await engine.execute(plan) { _ in }
    XCTAssertEqual(record.failures.map(\.source), [gone])
    XCTAssertEqual(try listing(), ["b-x.txt"])
    XCTAssertEqual(record.locations, [gone, sandbox.root.appendingPathComponent("b-x.txt")])
  }

  func testAFailedSwapPutsTheFirstItemBackUnderItsOwnName() async throws {
    let first = try write("first", to: "1-2.txt")
    let second = try write("second", to: "2-1.txt")
    let plan = plan([item(first), item(second)], swap)
    // A locked item refuses to be renamed: the swap cannot finish.
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: second.path)
    defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: second.path) }

    let record = await engine.execute(plan) { _ in }
    XCTAssertEqual(Set(record.failures.map(\.source)), [first, second])
    XCTAssertEqual(try listing(), ["1-2.txt", "2-1.txt"], "no temporary name left behind")
    XCTAssertEqual(try contents("1-2.txt"), "first")
    XCTAssertEqual(try contents("2-1.txt"), "second")
  }

  func testCancelMidBatchStopsBetweenGroupsAndUndoRestoresEveryName() async throws {
    let names = (1...6).map { "file\($0).txt" }
    let urls = try names.map { try write($0, to: $0) }
    let rule = BatchRenameRule.format(
      .nameAndCounter, text: "Trip", position: .afterName, startNumber: 1)
    let plan = plan(urls.map { item($0) }, rule)
    let engine = self.engine
    let record = await Task {
      await engine.execute(plan) { progress in
        // Cancels the task running the batch once two items are done.
        if progress.done == 2 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }.value
    XCTAssertTrue(record.cancelled)
    XCTAssertEqual(record.renames.count, 2)
    XCTAssertEqual(try listing().filter { $0.hasPrefix("Trip") }.count, 2)

    try undo(record)
    XCTAssertEqual(try listing(), names.sorted())
  }

  func testAnUndoThatFailsMidwayKeepsWhatItRevertedOnTheStack() async throws {
    let urls = try ["a.txt", "b.txt"].map { try write($0, to: $0) }
    let record = await engine.execute(
      plan(urls.map { item($0) }, .addText("-x", position: .afterName))
    ) { _ in }
    XCTAssertEqual(record.renames.count, 2)
    // The first item's new name is gone: Undo reverts the second, then stops.
    try FileManager.default.removeItem(at: sandbox.root.appendingPathComponent("a-x.txt"))
    let op = try XCTUnwrap(record.undoOperation)
    XCTAssertThrowsError(try UndoStack.applyInverse(of: op, using: operations)) { error in
      guard case UndoError.partial(let inverse, _, let failed, _) = error else {
        return XCTFail("expected a partial undo, got \(error)")
      }
      XCTAssertNotNil(inverse, "the second item's revert is recorded")
      XCTAssertEqual(failed.lastPathComponent, "a-x.txt")
    }
    XCTAssertEqual(try listing(), ["b.txt"])
  }

  func testTheFolderReaderSeesHiddenNamesAndTheVolumeCaseRule() throws {
    try sandbox.file(".hidden")
    try sandbox.file("Visible.txt")
    let folders = BatchRenameFolders.read([sandbox.root.path])
    let folder = try XCTUnwrap(folders[sandbox.root.path])
    XCTAssertEqual(Set(folder.names), [".hidden", "Visible.txt"])
    XCTAssertEqual(folder.isCaseSensitive, !(try sandbox.isCaseInsensitive()))
    XCTAssertNil(BatchRenameFolders.read(["/nonexistent-\(UUID().uuidString)"]).first)
  }
}
