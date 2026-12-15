import XCTest

@MainActor
/// The user guide's shortcut page is generated from the menu table: every
/// bound command is on it, titles are the menus' own, and the checked-in
/// page is current.
final class ShortcutsDocumentTests: XCTestCase {
  private func registry() -> CommandRegistry {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    return registry
  }

  func testEveryBoundCommandIsListedOnce() {
    let listed = ShortcutsDocument.sections.flatMap(\.ids)
    XCTAssertEqual(listed.count, Set(listed).count, "a command is listed twice")
    XCTAssertEqual(Set(listed), Set(BuiltinShortcut.table.keys))
  }

  func testTitlesAndKeysAreTheMenusOwn() {
    let page = ShortcutsDocument.markdown(registry: registry())
    XCTAssertTrue(page.hasPrefix("# Keyboard shortcuts\n"))
    XCTAssertTrue(page.contains("| Enclosing Folder | ⌘↑ |"))
    XCTAssertTrue(page.contains("| Delete Permanently… | ⇧⌘⌫ |"))
    XCTAssertTrue(page.contains("| Show Hidden Files | ⌃⌘H |"))
  }

  func testTheCheckedInPageIsCurrent() throws {
    let page = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/user/shortcuts.md")
    let onDisk = try String(contentsOf: page, encoding: .utf8)
    XCTAssertEqual(
      onDisk, ShortcutsDocument.markdown(registry: registry()),
      "docs/user/shortcuts.md is stale: run make docs")
  }
}
