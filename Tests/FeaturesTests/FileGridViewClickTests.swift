import AppKit
import SwiftUI
import XCTest

/// The icon grid driven by real mouse events in an off-screen window: a click
/// selects on press (SwiftUI's tap fires only on release, and never for a
/// press held too long), and the click that ends it does the rest. Events
/// synthesized with `window.sendEvent` reach the gestures on cells only, not
/// those on the grid's empty area (its click, the rubber band): those are
/// left to Manual QA, the band's geometry to MarqueeTests.
@MainActor
final class FileGridViewClickTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?

  /// How long the long-press test holds the button: well past the moment a
  /// tap gesture gives up.
  private let longPress = Duration.milliseconds(1_500)

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  private func hostGrid() async throws -> PaneModel {
    try harness.file("a.txt")
    try harness.file("b.txt")
    let pane = await harness.pane()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root = FileGridView(model: pane)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: 600, height: 400)
    window = hostOffScreen(
      NSHostingView(rootView: root), size: NSSize(width: 600, height: 400), styleMask: [.titled])
    try await Task.sleep(for: .milliseconds(300))  // the lazy grid lays its cells out
    return pane
  }

  /// The middle of cell `index` in the first row, in window coordinates.
  private func cell(_ index: Int, of pane: PaneModel) -> NSPoint {
    let width = pane.iconSide + 24  // GridCell.horizontalPadding
    let x = FileGridView.padding + CGFloat(index) * (width + FileGridView.columnSpacing) + width / 2
    let height = window?.contentView?.bounds.height ?? 0
    return NSPoint(x: x, y: height - FileGridView.padding - pane.iconSide / 2)
  }

  private func send(_ type: NSEvent.EventType, at point: NSPoint) {
    guard let window,
      let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
    else { return }
    window.sendEvent(event)
  }

  private func id(_ index: Int, in pane: PaneModel) -> FileItem.ID { pane.items[index].id }

  func testAClickSelectsOnPress() async throws {
    let pane = try await hostGrid()
    let point = cell(0, of: pane)
    send(.leftMouseDown, at: point)
    let onPress = await waitUntil { pane.selection == [self.id(0, in: pane)] }
    XCTAssertTrue(onPress, "selected while the button is still down")
    send(.leftMouseUp, at: point)
    XCTAssertEqual(pane.selection, [id(0, in: pane)])
  }

  func testALongPressStillSelects() async throws {
    let pane = try await hostGrid()
    let point = cell(1, of: pane)
    send(.leftMouseDown, at: point)
    try await Task.sleep(for: longPress)
    send(.leftMouseUp, at: point)
    let selected = await waitUntil { pane.selection == [self.id(1, in: pane)] }
    XCTAssertTrue(selected)
  }

  /// Several selected items can be dragged: the press keeps them, the click narrows.
  func testAPressInASelectionKeepsItUntilTheClickEnds() async throws {
    let pane = try await hostGrid()
    let both: Set<FileItem.ID> = [id(0, in: pane), id(1, in: pane)]
    pane.selection = both
    let point = cell(1, of: pane)
    send(.leftMouseDown, at: point)
    try await Task.sleep(for: .milliseconds(200))  // proving the selection does NOT change yet
    XCTAssertEqual(pane.selection, both)
    send(.leftMouseUp, at: point)
    let narrowed = await waitUntil { pane.selection == [self.id(1, in: pane)] }
    XCTAssertTrue(narrowed)
  }

  /// The press selects, so the click on the name finds the item sole-selected;
  /// that must not count as the slow second click of a rename.
  func testTheFirstClickOnANameDoesNotArmARename() async throws {
    let pane = try await hostGrid()
    let item = pane.items[0]
    pane.cellPressed(item)
    pane.cellClicked(item, onName: true)
    XCTAssertEqual(pane.selection, [item.id])
    XCTAssertNil(pane.slowClickRenameTask, "first click selects only")
    pane.cellPressed(item)
    pane.cellClicked(item, onName: true)
    XCTAssertNotNil(pane.slowClickRenameTask, "a second click on the name renames")
    pane.slowClickRenameTask?.cancel()
  }

  /// ⌘ held at the press toggles the item; that click never starts a rename.
  func testACommandClickTogglesWithoutArmingARename() async throws {
    let pane = try await hostGrid()
    let item = pane.items[0]
    pane.selection = [item.id]
    pane.input = { InputSnapshot(isCommandDown: true) }
    pane.cellPressed(item)
    pane.cellClicked(item, onName: true)
    XCTAssertEqual(pane.selection, [], "toggled off")
    XCTAssertNil(pane.slowClickRenameTask)
  }
}
