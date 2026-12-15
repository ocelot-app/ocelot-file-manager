import AppKit
import SwiftUI
import XCTest

/// The list's inline name field in an off-screen window: redraws that land
/// while a name is being typed (folder sizes, icons) must leave the field open.
@MainActor
final class FileTableViewRenameTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  private func hostList() async throws -> PaneModel {
    try harness.file("a.txt")
    try harness.dir("sub")
    let pane = await harness.pane()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root = FileTableView(model: pane, registry: registry)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: 600, height: 400)
    window = hostOffScreen(
      NSHostingView(rootView: root), size: NSSize(width: 600, height: 400), styleMask: [.titled])
    return pane
  }

  private var editedText: String? {
    guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else {
      return nil
    }
    return editor.string
  }

  func testFolderSizesLandingKeepTheNameFieldOpen() async throws {
    let pane = try await hostList()
    let file = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })
    pane.selection = [file.id]
    pane.beginRename()
    let editing = await waitUntil { self.editedText == "a.txt" }
    XCTAssertTrue(editing, "the name field takes the keyboard")

    pane.folderSizeTick &+= 1  // what a finished size walk does
    try await Task.sleep(for: .milliseconds(300))  // SwiftUI redraws the list
    XCTAssertEqual(pane.renamingID, file.id, "the rename goes on")
    XCTAssertEqual(editedText, "a.txt", "the field still has the keyboard")
    pane.cancelRename()
  }
}
