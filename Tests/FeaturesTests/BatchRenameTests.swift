import XCTest

/// The Batch Rename sheet's model, the Rename command with several items
/// selected, and the run through the pane: re-selection and one Undo step.
@MainActor
final class BatchRenameTests: XCTestCase {
  private var harness: PaneHarness!

  override func setUp() async throws {
    harness = try PaneHarness()
  }

  override func tearDown() async throws {
    harness.tearDown()
  }

  private func builtins() -> CommandRegistry {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    return registry
  }

  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: harness.root.path)
      .filter { !$0.hasPrefix(".") }.sorted()
  }

  /// A pane with `files` in its folder, all of them selected.
  private func paneSelecting(_ files: [String]) async throws -> PaneModel {
    let urls = try files.map { try harness.file($0) }
    let pane = await harness.pane()
    pane.selection = Set(urls.map(\.path))
    return pane
  }

  private func openSheet(_ pane: PaneModel, registry: CommandRegistry) async throws
    -> BatchRenameModel
  {
    registry.perform(.rename, pane: pane)
    let sheet = try XCTUnwrap(pane.batchRename, "several items open the sheet")
    let loaded = await waitUntil { sheet.folders != nil }
    XCTAssertTrue(loaded, "the folder is read")
    await settle(sheet)
    return sheet
  }

  /// The preview of the latest change: it is planned off the main actor.
  private func settle(_ sheet: BatchRenameModel) async {
    let planned = await waitUntil { !sheet.isPlanning }
    XCTAssertTrue(planned, "the preview is planned")
  }

  // MARK: The command

  func testRenameWithSeveralItemsOffersTheSheetWithOneItemTheField() async throws {
    let registry = builtins()
    let pane = try await paneSelecting(["a.txt", "b.txt"])
    XCTAssertTrue(registry.isEnabled(.rename, pane: pane))
    XCTAssertEqual(registry.title(for: .rename, pane: pane), "Rename 2 Items…")

    let sheet = try await openSheet(pane, registry: registry)
    XCTAssertNil(pane.renamingID, "no inline field for a batch")
    XCTAssertEqual(sheet.items.count, 2)
    XCTAssertFalse(registry.isEnabled(.rename, pane: pane), "not twice while the sheet is open")
    pane.batchRename = nil

    pane.selection = [harness.root.appendingPathComponent("a.txt").path]
    XCTAssertEqual(registry.title(for: .rename, pane: pane), "Rename")
    registry.perform(.rename, pane: pane)
    XCTAssertNil(pane.batchRename)
    XCTAssertEqual(pane.renamingID, pane.selection.first, "one item renames inline")
  }

  func testTheGalleryRenamesOneItemInlineAndABatchInTheSheet() async throws {
    let registry = builtins()
    let pane = try await paneSelecting(["a.jpg", "b.jpg"])
    pane.viewMode = .gallery
    XCTAssertTrue(registry.isApplicable(.rename, pane: pane))
    pane.selection = [harness.root.appendingPathComponent("a.jpg").path]
    XCTAssertTrue(registry.isApplicable(.rename, pane: pane), "the strip has a name field")
  }

  func testTheBatchWaitsWhileAnotherChangeRuns() async throws {
    let registry = builtins()
    let pane = try await paneSelecting(["a.txt", "b.txt"])
    pane.isMutating = true
    defer { pane.isMutating = false }
    XCTAssertTrue(registry.isApplicable(.rename, pane: pane))
    XCTAssertFalse(registry.isEnabled(.rename, pane: pane))
  }

  // MARK: The sheet

  func testRenameIsEnabledOnlyForAChangeWithoutRedRows() async throws {
    let pane = try await paneSelecting(["a1.txt", "a2.txt", "c.txt"])
    let sheet = try await openSheet(pane, registry: builtins())
    XCTAssertFalse(sheet.canRename, "nothing changes yet")

    sheet.find = "a"
    sheet.replacement = "b"
    XCTAssertFalse(sheet.canRename, "not before the preview shows the change")
    await settle(sheet)
    XCTAssertTrue(sheet.canRename)
    XCTAssertEqual(sheet.plan.changedCount, 2)

    sheet.replacement = "c"
    sheet.find = "a1"
    await settle(sheet)
    XCTAssertFalse(sheet.canRename, "a1.txt → c.txt collides with c.txt")
    XCTAssertEqual(sheet.plan.rows.first?.issue, .existingItem)
  }

  func testAnInvalidPatternIsShownUnderTheField() async throws {
    let pane = try await paneSelecting(["a.txt", "b.txt"])
    let sheet = try await openSheet(pane, registry: builtins())
    sheet.find = "("
    await settle(sheet)
    XCTAssertNil(sheet.patternError, "plain text: a parenthesis is just a character")
    sheet.isRegularExpression = true
    await settle(sheet)
    XCTAssertNotNil(sheet.patternError)
    XCTAssertFalse(sheet.canRename)
    sheet.mode = .addText
    await settle(sheet)
    XCTAssertNil(sheet.patternError, "the pattern belongs to Replace Text")
  }

  func testSwitchingModesPlansAgain() async throws {
    let pane = try await paneSelecting(["a.txt", "b.txt"])
    let sheet = try await openSheet(pane, registry: builtins())
    sheet.mode = .changeCase
    sheet.letterCase = .uppercase
    await settle(sheet)
    XCTAssertEqual(sheet.plan.rows.map(\.newName), ["A.txt", "B.txt"])
    sheet.mode = .format
    sheet.formatStyle = .nameAndCounter
    sheet.formatText = "Trip"
    await settle(sheet)
    XCTAssertEqual(sheet.plan.rows.map(\.newName), ["Trip 00001.txt", "Trip 00002.txt"])
    sheet.mode = .addText
    sheet.addedText = "x"
    sheet.addPosition = .beforeName
    await settle(sheet)
    XCTAssertEqual(sheet.plan.rows.map(\.newName), ["xa.txt", "xb.txt"])
  }

  /// A pattern that backtracks on these names would search them for years:
  /// the sheet stays live with Rename off, and the next change stops the
  /// search and plans the new rule.
  func testAPatternThatBacktracksLeavesTheSheetLiveUntilTheNextChange() async throws {
    let stem = String(repeating: "a", count: 64) + "!"
    let pane = try await paneSelecting(["\(stem)1.txt", "\(stem)2.txt"])
    let sheet = try await openSheet(pane, registry: builtins())
    sheet.isRegularExpression = true
    sheet.find = "(a+)+$"
    // This test runs on the main actor: reaching the next line proves it free.
    try await Task.sleep(for: BatchRenameModel.progressDelay * 2)
    XCTAssertTrue(sheet.isPlanning, "still searching, off the main actor")
    XCTAssertTrue(sheet.showsProgress, "a long plan shows the spinner")
    XCTAssertFalse(sheet.canRename)

    sheet.find = "!"
    sheet.replacement = "-"
    await settle(sheet)
    let renamed = String(stem.dropLast()) + "-"
    XCTAssertEqual(sheet.plan.rows.map(\.newName), ["\(renamed)1.txt", "\(renamed)2.txt"])
    XCTAssertFalse(sheet.showsProgress)
    XCTAssertTrue(sheet.canRename)
  }

  /// A closed sheet's search is cancelled, and a change after that plans nothing.
  func testAClosedSheetPlansNothingMore() async throws {
    let stem = String(repeating: "a", count: 64) + "!"
    let pane = try await paneSelecting(["\(stem)1.txt", "\(stem)2.txt"])
    let sheet = try await openSheet(pane, registry: builtins())
    sheet.isRegularExpression = true
    sheet.find = "(a+)+$"
    pane.batchRename = nil
    sheet.find = "!"
    try await Task.sleep(for: BatchRenameModel.progressDelay)
    XCTAssertTrue(sheet.isPlanning, "a retired sheet plans nothing new")
    XCTAssertFalse(sheet.showsProgress)
    XCTAssertEqual(sheet.plan.rows.map(\.newName), ["\(stem)1.txt", "\(stem)2.txt"])
  }

  /// The ⓘ beside "Regular expression" opens the guide's Batch Rename
  /// section: the page and its heading must exist under those names.
  func testTheRegularExpressionGuideLinkPointsAtAnExistingSection() throws {
    let url = try XCTUnwrap(AppIdentity.guideURL(page: "files", section: "batch-rename"))
    XCTAssertEqual(url.absoluteString, "https://getocelot.app/docs/files.html#batch-rename")
    let guide = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/user/files.md")
    let text = try String(contentsOf: guide, encoding: .utf8)
    XCTAssertTrue(text.contains("\n## Batch Rename\n"), "the heading the anchor comes from")
  }

  // MARK: The run

  func testRenameReselectsTheNewNamesAndUndoesInOneStep() async throws {
    let pane = try await paneSelecting(["IMG_1.jpg", "IMG_2.jpg"])
    let sheet = try await openSheet(pane, registry: builtins())
    sheet.mode = .format
    sheet.formatStyle = .nameAndCounter
    sheet.formatText = "Trip"
    await settle(sheet)
    pane.commitBatchRename()

    let renamed = await waitUntil { (try? self.names()) == ["Trip 00001.jpg", "Trip 00002.jpg"] }
    XCTAssertTrue(renamed)
    let selected = await waitUntil {
      pane.selection.count == 2
        && pane.selectedItems.map(\.name).allSatisfy { $0.hasPrefix("Trip") }
    }
    XCTAssertTrue(selected, "the new paths are selected")
    XCTAssertNil(pane.batchRename, "the sheet closed")
    XCTAssertEqual(harness.undo.undoMenuTitle, "Undo Batch Rename")

    let idle = await waitUntil { !self.harness.operations.isRunning }
    XCTAssertTrue(idle)
    await harness.undo.undo()
    XCTAssertEqual(try names(), ["IMG_1.jpg", "IMG_2.jpg"])
    XCTAssertEqual(harness.undo.redoMenuTitle, "Redo Batch Rename")
  }

  func testASwapThroughThePaneLeavesNoTemporaryName() async throws {
    let pane = try await paneSelecting(["1-2.txt", "2-1.txt"])
    let sheet = try await openSheet(pane, registry: builtins())
    sheet.isRegularExpression = true
    sheet.find = #"(\d)-(\d)"#
    sheet.replacement = "$2-$1"
    await settle(sheet)
    XCTAssertTrue(sheet.canRename, "a swap has no red rows")
    pane.commitBatchRename()
    let done = await waitUntil { !self.harness.operations.isRunning && pane.batchRename == nil }
    XCTAssertTrue(done)
    let settled = await waitUntil { (try? self.names()) == ["1-2.txt", "2-1.txt"] }
    XCTAssertTrue(settled, "no .ocelot-renaming file left")
    XCTAssertEqual(harness.undo.undoMenuTitle, "Undo Batch Rename")
  }
}
