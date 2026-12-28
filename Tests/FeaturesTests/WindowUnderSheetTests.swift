import AppKit
import XCTest

/// What the menu bar may touch while a sheet covers a window. The keyboard is
/// in the sheet then: a menu shortcut must not reach the files behind it.
@MainActor
final class WindowUnderSheetTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testTheMenuBarSeesNoPaneUnderASheet() async throws {
    try harness.file("a.txt")
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    let pane = window.activePane
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 1 }
    XCTAssertTrue(listed)
    pane.selection = Set(pane.items.map(\.id))
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let commands: [CommandID] = [.moveToTrash, .deletePermanently, .duplicate, .newTab, .cut]
    for id in commands {
      XCTAssertTrue(registry.isEnabledInMenuBar(id, pane: pane.forMenuBar), id.rawValue)
    }

    window.isUnderSheet = true
    for id in commands {
      XCTAssertFalse(registry.isEnabledInMenuBar(id, pane: pane.forMenuBar), id.rawValue)
    }
    registry.perform(.duplicate, pane: pane.forMenuBar)
    XCTAssertFalse(pane.isMutating, "an item chosen before the menu was redrawn does nothing")

    window.isUnderSheet = false
    XCTAssertTrue(pane.forMenuBar === pane)
  }

  /// The order AppKit's own sheets give: covered from the first moment, free
  /// again when the sheet has gone.
  func testASheetIsSeenWhileItIsOpen() async throws {
    let size = NSSize(width: 300, height: 200)
    let host = hostOffScreen(NSView(), size: size, styleMask: [.titled])
    let sheet = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
      defer: false)
    sheet.isReleasedWhenClosed = false
    defer { host.close() }
    var seen: [Bool] = []
    let observers = SheetObserver.observe(host) { seen.append($0) }
    defer { observers.forEach(NotificationCenter.default.removeObserver) }
    XCTAssertEqual(seen, [false])

    host.beginSheet(sheet) { _ in }
    let covered = await waitUntil { seen == [false, true] }
    XCTAssertTrue(covered, "\(seen)")
    host.endSheet(sheet)
    let free = await waitUntil { seen == [false, true, false] }
    XCTAssertTrue(free, "\(seen)")
  }
}
