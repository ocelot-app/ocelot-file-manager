import AppKit
import SwiftUI
import XCTest

/// Properties rendered for real (an off-screen window, no GUI scripting):
/// view-model tests cannot see that a section never loads because its view
/// never appears.
@MainActor
final class InfoPanelRenderingTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?
  let service = PermissionService()

  override func setUpWithError() throws {
    harness = try PaneHarness()
    harness.settings.set(true, forKey: AppSettings.Key.permissionsExpanded)  // collapsed by default
  }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  /// Hosts the panel far outside every screen; returns the hosting view.
  private func host(_ pane: PaneModel) -> NSView {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let extensions = ProExtensions()  // no module
    let root = InfoPanelView(pane: pane).environment(registry).environment(extensions)
      .defaultAppStorage(harness.settings)
    let hosting = NSHostingView(rootView: root)
    window = hostOffScreen(hosting, size: NSSize(width: 320, height: 1_400))
    return hosting
  }

  private func flagCheckboxes(in view: NSView) -> [NSButton] {
    var found: [NSButton] = []
    if let button = view as? NSButton, button.identifier == MixedStateCheckbox.identifier {
      found.append(button)
    }
    for child in view.subviews { found += flagCheckboxes(in: child) }
    return found
  }

  /// Privilege menus, recognised by their title (other pop-ups, like ⋯, have none of these).
  private func privilegeMenus(in view: NSView) -> [NSPopUpButton] {
    let titles = Set(
      AccessLevel.allCases.map(\.title) + [String(localized: "Custom"), String(localized: "Mixed")])
    var found: [NSPopUpButton] = []
    if let popUp = view as? NSPopUpButton, titles.contains(popUp.titleOfSelectedItem ?? popUp.title)
    {
      found.append(popUp)
    }
    for child in view.subviews { found += privilegeMenus(in: child) }
    return found
  }

  /// Waits for the flags (they come with the loaded permissions), then a moment more for the table.
  private func settle(_ view: NSView) async {
    _ = await waitUntil(.seconds(5)) {
      view.layoutSubtreeIfNeeded()
      return self.flagCheckboxes(in: view).count >= 3
    }
    try? await Task.sleep(for: .milliseconds(200))
    view.layoutSubtreeIfNeeded()
  }

  func testASelectedFileShowsFlagsAndFindersTableInBothEditions() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.selection = [file.path]
    let hosting = host(pane)
    await settle(hosting)
    XCTAssertEqual(flagCheckboxes(in: hosting).count, 3, "Hidden, Locked, Hide extension")
    XCTAssertTrue(flagCheckboxes(in: hosting).allSatisfy(\.isEnabled), "the test owns the file")
    XCTAssertEqual(privilegeMenus(in: hosting).count, 3, "owner, group, everyone")
  }

  func testTheFolderOnScreenAndASelectionShowTheTableToo() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    let hosting = host(pane)
    await settle(hosting)
    XCTAssertEqual(privilegeMenus(in: hosting).count, 3, "nothing selected: the folder on screen")

    pane.selection = [a.path, b.path]
    await settle(hosting)
    XCTAssertEqual(privilegeMenus(in: hosting).count, 3, "several items: one set of rows for all")
  }

  func testTheTableIsCollapsedUntilOpened() async throws {
    harness.settings.removeObject(forKey: AppSettings.Key.permissionsExpanded)
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.selection = [file.path]
    let hosting = host(pane)
    await settle(hosting)
    XCTAssertEqual(flagCheckboxes(in: hosting).count, 3)
    XCTAssertEqual(privilegeMenus(in: hosting).count, 0, "the table stays folded")
  }

  func testWithoutTheProModuleACLRowsAreReadOnly() async throws {
    let file = try harness.file("shared.txt")
    let everyone = try XCTUnwrap(Principal.everyone)
    _ = try service.apply(
      .acl(ACL(entries: [ACLEntry(principal: everyone, rights: AccessLevel.readRights)])), to: file)
    let pane = await harness.pane()
    pane.selection = [file.path]
    let hosting = host(pane)
    await settle(hosting)
    XCTAssertEqual(
      privilegeMenus(in: hosting).count, 3, "the ACL row is shown, its level is not a menu")
  }
}
