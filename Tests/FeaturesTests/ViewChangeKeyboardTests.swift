import AppKit
import SwiftUI
import XCTest

/// Who has the keyboard after a change of the view mode, in an off-screen
/// window: the new view, so that the arrows, F2 and Delete go on working. The
/// icon view and the gallery take it through SwiftUI, which needs the key
/// window: those are left to Manual QA.
@MainActor
final class ViewChangeKeyboardTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?
  private var state: WindowState?

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  /// The view of the pane's mode, replaced when the mode changes, and a field
  /// that can hold the keyboard beside it.
  private struct Host: View {
    let pane: PaneModel
    let registry: CommandRegistry
    @State private var text = ""

    var body: some View {
      VStack {
        TextField("Search", text: $text)
        switch pane.viewMode {
        case .list: FileTableView(model: pane, registry: registry)
        case .gallery: GalleryView(model: pane)
        default: FileGridView(model: pane)
        }
      }
    }
  }

  private func host(_ mode: ViewMode) async throws -> PaneModel {
    try harness.file("a.txt")
    let state = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    self.state = state
    let pane = state.activePane
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 1 }
    XCTAssertTrue(listed)
    pane.setViewMode(mode)
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root = Host(pane: pane, registry: registry)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: 600, height: 400)
    window = hostOffScreen(
      NSHostingView(rootView: root), size: NSSize(width: 600, height: 400), styleMask: [.titled])
    return pane
  }

  private var listHasKeyboard: Bool { window?.firstResponder is FileNSTableView }

  private func views(in view: NSView?) -> [NSView] {
    guard let view else { return [] }
    return [view] + view.subviews.flatMap { views(in: $0) }
  }

  func testTheListTakesTheKeyboardFromTheViewItReplaces() async throws {
    for mode in [ViewMode.gridMedium, .gallery] {
      let pane = try await host(mode)
      window?.makeFirstResponder(nil)
      XCTAssertFalse(listHasKeyboard)
      pane.setViewMode(.list)
      let taken = await waitUntil { self.listHasKeyboard }
      XCTAssertTrue(taken, mode.rawValue)
      window?.close()
    }
  }

  func testTheListLeavesTheKeyboardToAFieldThatHoldsIt() async throws {
    let pane = try await host(.gridMedium)
    let field = try XCTUnwrap(
      views(in: window?.contentView).compactMap { $0 as? NSTextField }.first { $0.isEditable })
    window?.makeFirstResponder(field)
    let editor = window?.firstResponder
    XCTAssertTrue(editor is NSText)
    pane.setViewMode(.list)
    let shown = await waitUntil {
      self.views(in: self.window?.contentView).contains { $0 is FileNSTableView }
    }
    XCTAssertTrue(shown)
    try await Task.sleep(for: Timing.keyboardSettleDelay * 4)
    XCTAssertTrue(window?.firstResponder === editor)
  }

  func testAPaneWithTextBeingEditedGivesNoKeyboard() async throws {
    let pane = try await host(.list)
    XCTAssertTrue(pane.givesKeyboardToNewView)
    pane.isEditingPath = true
    XCTAssertFalse(pane.givesKeyboardToNewView)
  }
}
