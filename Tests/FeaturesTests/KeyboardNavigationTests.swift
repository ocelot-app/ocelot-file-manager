import AppKit
import XCTest

/// Arrow keys in the grid and the filmstrip (`PaneModel.moveSelection`,
/// with Shift `extendSelection`) and the grid's column count that ↑↓ move over.
@MainActor
final class KeyboardNavigationTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Ten files `f0`…`f9`, listed in that order.
  private func paneWithTenFiles() async throws -> PaneModel {
    for index in 0..<10 { try harness.file("f\(index).txt") }
    return await harness.pane()
  }

  private func selectedName(_ pane: PaneModel) -> String? {
    pane.selection.count == 1 ? pane.selectedItems.first?.name : nil
  }

  func testNothingSelectedStartsAtEitherEnd() async throws {
    let pane = try await paneWithTenFiles()
    pane.moveSelection(by: 1)
    XCTAssertEqual(selectedName(pane), "f0.txt")
    pane.clearSelection()
    pane.moveSelection(by: -4)
    XCTAssertEqual(selectedName(pane), "f9.txt")
  }

  func testStepsAndRowsStayPutPastTheEnds() async throws {
    let pane = try await paneWithTenFiles()
    pane.selectFirst()
    pane.moveSelection(by: -1)
    XCTAssertEqual(selectedName(pane), "f0.txt", "← on the first item")
    pane.moveSelection(by: -4)
    XCTAssertEqual(selectedName(pane), "f0.txt", "↑ in the first row")
    pane.moveSelection(by: 4)
    XCTAssertEqual(selectedName(pane), "f4.txt", "↓ one row of four")
    pane.selectLast()
    pane.moveSelection(by: 1)
    XCTAssertEqual(selectedName(pane), "f9.txt", "→ on the last item")
    pane.moveSelection(by: 4)
    XCTAssertEqual(selectedName(pane), "f9.txt", "↓ in the last row")
  }

  /// Rows of four: f0–f3, f4–f7, f8–f9. ↓ from f6 has nothing below it.
  func testDownAboveAShorterLastRowLandsOnTheLastItem() async throws {
    let pane = try await paneWithTenFiles()
    pane.selection = [try XCTUnwrap(pane.items.first { $0.name == "f6.txt" }).id]
    pane.moveSelection(by: 4)
    XCTAssertEqual(selectedName(pane), "f9.txt")
  }

  func testSeveralSelectedMoveFromTheEdgeInTheDirectionOfTravel() async throws {
    let pane = try await paneWithTenFiles()
    let names: Set = ["f2.txt", "f5.txt"]
    pane.selection = Set(pane.items.filter { names.contains($0.name) }.map(\.id))
    pane.moveSelection(by: 1)
    XCTAssertEqual(selectedName(pane), "f6.txt", "→ continues after the last selected")
    pane.selection = Set(pane.items.filter { names.contains($0.name) }.map(\.id))
    pane.moveSelection(by: -1)
    XCTAssertEqual(selectedName(pane), "f1.txt", "← continues before the first selected")
  }

  func testAnEmptyFolderIgnoresTheArrows() async {
    let pane = await harness.pane()
    pane.moveSelection(by: 1)
    XCTAssertTrue(pane.selection.isEmpty)
  }

  /// The gallery reads keys from the window (the preview can hold the keyboard):
  /// plain arrows step through the strip, Home / End and ⌘-arrows are the pane's.
  func testGalleryArrowsStepAndOtherKeysAreThePanes() async throws {
    let pane = try await paneWithTenFiles()
    let registry = CommandRegistry()
    func press(_ key: PaneKey, command: Bool = false) -> Bool {
      pane.handleGalleryKey(key, command: command, shift: false, registry: registry)
    }
    XCTAssertTrue(press(.right))
    XCTAssertEqual(selectedName(pane), "f0.txt", "nothing selected: → starts at the first")
    XCTAssertTrue(press(.down))
    XCTAssertEqual(selectedName(pane), "f1.txt", "↓ is → in the one-row strip")
    XCTAssertTrue(press(.end))
    XCTAssertEqual(selectedName(pane), "f9.txt")
    XCTAssertTrue(press(.up))
    XCTAssertEqual(selectedName(pane), "f8.txt")
    XCTAssertTrue(press(.home))
    XCTAssertEqual(selectedName(pane), "f0.txt")
    _ = press(.right, command: true)
    XCTAssertEqual(selectedName(pane), "f0.txt", "⌘→ is Forward, not a step")
  }

  private func names(_ pane: PaneModel) -> [String] {
    pane.selectedItems.map(\.name).sorted()
  }

  private func select(_ name: String, in pane: PaneModel) throws {
    pane.selection = [try XCTUnwrap(pane.items.first { $0.name == name }).id]
  }

  func testShiftArrowsGrowAndShrinkARunFromWhereItStarted() async throws {
    let pane = try await paneWithTenFiles()
    try select("f2.txt", in: pane)
    pane.extendSelection(by: 1)
    pane.extendSelection(by: 1)
    XCTAssertEqual(names(pane), ["f2.txt", "f3.txt", "f4.txt"])
    pane.extendSelection(by: -1)
    XCTAssertEqual(names(pane), ["f2.txt", "f3.txt"], "moving back shrinks the run")
    pane.extendSelection(by: -1)
    pane.extendSelection(by: -1)
    XCTAssertEqual(names(pane), ["f1.txt", "f2.txt"], "and grows past the anchor the other way")
  }

  /// Rows of four: Shift+↓ from f1 takes everything up to f5, and past the
  /// last row lands on the last item.
  func testShiftArrowsInTheGridTakeWholeRows() async throws {
    let pane = try await paneWithTenFiles()
    try select("f1.txt", in: pane)
    pane.extendSelection(by: 4)
    XCTAssertEqual(names(pane), ["f1.txt", "f2.txt", "f3.txt", "f4.txt", "f5.txt"])
    pane.extendSelection(by: 4)
    pane.extendSelection(by: 4)
    XCTAssertEqual(pane.selection.count, 9, "f1…f9: ↓ above the short last row lands on f9")
    pane.extendSelection(by: 4)
    XCTAssertEqual(pane.selection.count, 9, "and stays put there")
  }

  func testAClickStartsANewRunAndNothingSelectedStartsAtAnEnd() async throws {
    let pane = try await paneWithTenFiles()
    pane.extendSelection(by: 1)
    XCTAssertEqual(names(pane), ["f0.txt"], "nothing selected: Shift+→ starts at the first")
    pane.extendSelection(by: 1)
    try select("f7.txt", in: pane)  // a click elsewhere
    pane.extendSelection(by: -1)
    XCTAssertEqual(names(pane), ["f6.txt", "f7.txt"], "the run starts again at the clicked item")
    let several: Set = ["f2.txt", "f3.txt", "f4.txt"]
    pane.selection = Set(pane.items.filter { several.contains($0.name) }.map(\.id))
    pane.extendSelection(by: 1)
    XCTAssertEqual(
      names(pane), ["f2.txt", "f3.txt", "f4.txt", "f5.txt"], "Shift+↓ adds the next below")
  }

  /// The gallery extends with Shift; the list leaves Shift+arrows to its
  /// table, which extends the selection itself.
  func testShiftArrowsInTheGalleryExtendAndTheListLeavesThemToTheTable() async throws {
    let pane = try await paneWithTenFiles()
    try select("f4.txt", in: pane)
    XCTAssertTrue(
      pane.handleGalleryKey(.right, command: false, shift: true, registry: CommandRegistry()))
    XCTAssertEqual(names(pane), ["f4.txt", "f5.txt"])
    for key in [PaneKey.up, .down, .left, .right] {
      XCTAssertNil(PaneKeyMap.action(for: key, command: false, shift: true, hasSelection: true))
    }
  }

  func testGalleryKeysWaitWhileTextIsEdited() async throws {
    let pane = try await paneWithTenFiles()
    pane.isEditingPath = true
    XCTAssertFalse(
      pane.handleGalleryKey(.right, command: false, shift: false, registry: CommandRegistry()))
    XCTAssertTrue(pane.selection.isEmpty)
  }

  /// The list and the gallery read AppKit events through one mapping.
  func testKeyEventsMapToPaneKeys() throws {
    func event(_ characters: String) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: 0))
    }
    func scalar(_ code: Int) -> String { String(Character(UnicodeScalar(UInt16(code))!)) }
    XCTAssertEqual(PaneKey(event: try event(scalar(NSLeftArrowFunctionKey))), .left)
    XCTAssertEqual(PaneKey(event: try event(scalar(NSDownArrowFunctionKey))), .down)
    XCTAssertEqual(PaneKey(event: try event(scalar(NSHomeFunctionKey))), .home)
    XCTAssertEqual(PaneKey(event: try event(scalar(NSEndFunctionKey))), .end)
    XCTAssertEqual(PaneKey(event: try event(" ")), .space)
    XCTAssertNil(PaneKey(event: try event("a")), "letters are not pane keys")
  }

  /// Matches the adaptive grid: 12 pt padding each side, 8 pt between columns.
  func testGridColumnCount() {
    XCTAssertEqual(FileGridView.columnCount(width: 0, minimum: 104), 1, "not measured yet")
    XCTAssertEqual(FileGridView.columnCount(width: 100, minimum: 104), 1, "narrower than a column")
    // 24 + 4 × 104 + 3 × 8 = 464 holds four columns; one point less holds three.
    XCTAssertEqual(FileGridView.columnCount(width: 464, minimum: 104), 4)
    XCTAssertEqual(FileGridView.columnCount(width: 463, minimum: 104), 3)
  }
}
