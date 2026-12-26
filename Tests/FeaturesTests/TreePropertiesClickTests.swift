import AppKit
import SwiftUI
import XCTest

/// Properties shows a sidebar row; a click in the file area brings it back to
/// the pane even when the item was selected already, in every view mode.
@MainActor
final class TreePropertiesClickTests: TreeCommandTestCase {
  private var window: NSWindow?
  private var state: WindowState!
  private let size = NSSize(width: 600, height: 400)

  override func tearDown() async throws {
    window?.close()
    window = nil
    state?.retire()
    try await super.tearDown()
  }

  private func check(_ prepare: (PaneModel) async throws -> Void) async throws {
    state = WindowState(startURL: shown) { [harness] url in harness!.makePane(at: url) }
    let pane = state.activePane
    await pane.reloadAndWait()
    try await prepare(pane)
    pane.selection = [decoy.path]
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root = PaneView(model: pane)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: root), size: size, styleMask: [.titled])
    try await Task.sleep(for: .milliseconds(300))  // the lazy views lay their cells out

    state.showProperties(of: try subject(folder))
    click(at: NSPoint(x: 300, y: -5))
    XCTAssertNotNil(state.inspectedRow, "a click outside the file area is no choice in it")
    click(at: NSPoint(x: 300, y: 200))
    XCTAssertNil(state.inspectedRow, "the click brings the panel back to the pane")
    XCTAssertTrue(state.inspectorPresented)
  }

  /// Local monitors see what the application sends, not what a window is handed.
  private func click(at point: NSPoint) {
    guard let window else { return XCTFail("no window") }
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseDown ? 1 : 0)
      else { return XCTFail("no event") }
      NSApplication.shared.sendEvent(event)
    }
  }

  func testInTheList() async throws { try await check { $0.setViewMode(.list) } }
  func testInTheIconView() async throws { try await check { $0.setViewMode(.gridMedium) } }
  func testInTheGallery() async throws { try await check { $0.setViewMode(.gallery) } }
  func testInGroupedResults() async throws {
    try await check { pane in
      pane.resultGrouping = .folder
      pane.searchText = "decoy"
      await self.expect { !pane.isSearchRunning && pane.searchResults.map(\.name) == ["decoy.txt"] }
      XCTAssertTrue(pane.showsGroupedResults)
    }
  }
}
