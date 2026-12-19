import AppKit
import SwiftUI
import XCTest

/// The browser toolbar as AppKit receives it, hosted the way the app hosts
/// it (on the detail column of a split view) in an off-screen window.
@MainActor
final class ToolbarItemsTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?
  /// Each test its own toolbar id: toolbars sharing an id share a
  /// configuration in-process, and AppKit autosaves it in the standard
  /// defaults domain under this key, which tearDown removes.
  private let toolbarID = "ocelot.browser.test-\(UUID().uuidString)"

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    ToolbarCommandButton.onRender = nil
    window?.close()
    window = nil
    UserDefaults.standard.removeObject(forKey: "NSToolbar Configuration \(toolbarID)")
    harness.tearDown()
  }

  private func hostToolbar(
    _ configure: (CommandRegistry) -> Void = { _ in }
  ) async throws -> (toolbar: NSToolbar, state: WindowState) {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    configure(registry)
    let state = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    await state.activePane.reloadAndWait()
    let id = toolbarID
    let root = NavigationSplitView {
      Text("Sidebar")
    } detail: {
      Color.clear.frame(minWidth: 700, minHeight: 300)
        .toolbar(id: id) { BrowserToolbarItems(window: state, registry: registry) }
        .searchable(text: .constant(""), placement: .toolbar)
    }
    .environment(registry).environment(ProExtensions())
    let window = NSWindow(contentViewController: NSHostingController(rootView: root))
    window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
    window.setFrame(NSRect(x: -20_000, y: -20_000, width: 1_400, height: 400), display: false)
    window.isReleasedWhenClosed = false
    window.orderBack(nil)
    self.window = window
    let installed = await waitUntil {
      window.contentView?.layoutSubtreeIfNeeded()
      return window.toolbar != nil
    }
    XCTAssertTrue(installed)
    return (try XCTUnwrap(window.toolbar), state)
  }

  private func shown(_ toolbar: NSToolbar) -> [String] {
    toolbar.items.map(\.itemIdentifier.rawValue)
  }
  private func allowed(_ toolbar: NSToolbar) -> [String] {
    (toolbar.delegate?.toolbarAllowedItemIdentifiers?(toolbar) ?? []).map(\.rawValue)
  }

  func testTheDefaultSetIsAlignedToTheTrailingEdge() async throws {
    let toolbar = try await hostToolbar().toolbar
    XCTAssertTrue(toolbar.allowsUserCustomization)
    let commands = shown(toolbar).filter { $0.hasPrefix("ocelot.") }
    XCTAssertEqual(
      commands,
      [CommandID.goBack, .goForward, .goUp, .newFolder].map(\.rawValue)
        + ["ocelot.toolbar.clipboard", CommandID.moveToTrash.rawValue]
        + ["ocelot.toolbar.viewMode", "ocelot.toolbar.sort", CommandID.getInfo.rawValue])
    if #available(macOS 26.0, *) {
      let flexible = NSToolbarItem.Identifier.flexibleSpace.rawValue
      XCTAssertEqual(
        shown(toolbar).filter { $0 == flexible }.count, 1,
        "one flexible space, after navigation; none of SwiftUI's before the search field")
      XCTAssertEqual(shown(toolbar).firstIndex(of: flexible), 3)
    }
  }

  func testThePaletteOffersEachExtraOnceAndNoGoToFolder() async throws {
    let toolbar = try await hostToolbar().toolbar
    let palette = allowed(toolbar)
    for id in [
      "ocelot.toolbar.newMenu", "ocelot.toolbar.pasteMenu", "ocelot.toolbar.viewMenu",
      CommandID.rename.rawValue,
      CommandID.undo.rawValue,
      CommandID.toggleHidden.rawValue,
    ] {
      XCTAssertTrue(palette.contains(id), id)
    }
    XCTAssertFalse(
      palette.contains(CommandID.editPath.rawValue), "the tab strip has its own button")
    XCTAssertFalse(palette.contains { $0.hasPrefix("plugin:") }, "plugins get no toolbar buttons")
    for id in [CommandID.cut, .copy, .paste] {
      XCTAssertFalse(palette.contains(id.rawValue), "\(id.rawValue) lives in its group only")
    }
    XCTAssertFalse(
      palette.contains("ocelot.toolbar.viewGroup"),
      "the view modes have one control, the switcher; a group of buttons splits in Icon and Text")
    XCTAssertEqual(Set(palette).count, palette.count - duplicatesAllowed(palette))
    if #available(macOS 26.0, *) {
      XCTAssertEqual(
        palette.filter { $0 == NSToolbarItem.Identifier.space.rawValue }.count, 1,
        "every declared spacer is a palette entry of its own")
    }
  }

  /// Only system spacers may repeat; every control is listed once.
  private func duplicatesAllowed(_ palette: [String]) -> Int {
    let spacers: Set<String> = [
      NSToolbarItem.Identifier.space.rawValue, NSToolbarItem.Identifier.flexibleSpace.rawValue,
    ]
    let spacerEntries = palette.filter { spacers.contains($0) }
    return spacerEntries.count - Set(spacerEntries).count
  }

  /// A module offers its commands for the palette; they never start on the
  /// toolbar, an unregistered or built-in id is not offered twice.
  func testAModuleCommandWaitsInThePalette() async throws {
    let moduleCommand = CommandID("test.module.command")
    let toolbar = try await hostToolbar { registry in
      registry.register(CommandDescriptor(id: moduleCommand, title: "Module")) { _, _ in }
      registry.offerOnToolbar(moduleCommand, symbol: "star")
      registry.offerOnToolbar(moduleCommand, symbol: "star")
      registry.offerOnToolbar(CommandID("test.not.registered"), symbol: "star")
      registry.offerOnToolbar(.cut, symbol: "star")
    }.toolbar
    let palette = allowed(toolbar)
    XCTAssertEqual(palette.filter { $0 == moduleCommand.rawValue }.count, 1)
    XCTAssertFalse(palette.contains("test.not.registered"))
    XCTAssertFalse(
      palette.contains(CommandID.cut.rawValue), "a module cannot bring back a single Cut")
    XCTAssertFalse(shown(toolbar).contains(moduleCommand.rawValue), "never shown by default")
  }

  /// The split view brings no sidebar button into this toolbar, so the
  /// palette offers the one there is.
  func testThePaletteHasTheOnlySidebarButton() async throws {
    let toolbar = try await hostToolbar().toolbar
    XCTAssertFalse(shown(toolbar).contains { $0.localizedCaseInsensitiveContains("sidebar") })
    XCTAssertEqual(
      allowed(toolbar).filter { $0.localizedCaseInsensitiveContains("sidebar") },
      [CommandID.toggleSidebar.rawValue])
  }

  /// A module's mode switcher waits in the palette as one item.
  func testAModuleChoiceIsOneItemInThePalette() async throws {
    let toolbar = try await hostToolbar { registry in
      for id in ["a", "b"].map({ CommandID("test.mode.\($0)") }) {
        registry.register(CommandDescriptor(id: id, title: "Mode")) { _, _ in }
        registry.setCheckmark(id) { _ in false }
      }
      registry.offerChoiceOnToolbar(
        "test.toolbar.mode", title: "Mode",
        choices: [
          ToolbarOffer(id: CommandID("test.mode.a"), symbol: "star"),
          ToolbarOffer(id: CommandID("test.mode.b"), symbol: "star"),
        ])
    }.toolbar
    let palette = allowed(toolbar)
    XCTAssertEqual(palette.filter { $0 == "test.toolbar.mode" }.count, 1)
    XCTAssertFalse(palette.contains("test.mode.a"), "its commands are segments, not buttons")
    XCTAssertFalse(shown(toolbar).contains("test.toolbar.mode"), "never shown by default")
  }

  /// A switcher needs commands that say which one is on, each offered once.
  func testAChoiceOfferRefusesCommandsItCannotShow() {
    let registry = CommandRegistry()
    let checked = CommandID("test.checked")
    let plain = CommandID("test.plain")
    for id in [checked, plain] {
      registry.register(CommandDescriptor(id: id, title: "Mode")) { _, _ in }
    }
    registry.setCheckmark(checked) { _ in true }
    let offer = { (ids: [CommandID]) in
      registry.offerChoiceOnToolbar(
        "test.toolbar.mode", title: "Mode",
        choices: ids.map { ToolbarOffer(id: $0, symbol: "star") })
    }
    offer([checked, plain])
    offer([checked, CommandID("test.not.registered")])
    offer([checked, checked])
    offer([checked])
    XCTAssertTrue(registry.toolbarChoiceOffers.isEmpty)
    registry.offerOnToolbar(checked, symbol: "star")
    registry.setCheckmark(plain) { _ in false }
    offer([checked, plain])
    XCTAssertTrue(registry.toolbarChoiceOffers.isEmpty, "a command already offered as a button")
  }

  /// A toggle fills its symbol while it is on, as Properties does.
  func testShowHiddenFilesShowsItsState() async throws {
    let entry = try XCTUnwrap(
      BrowserToolbarItems.paletteCommands.first { $0.id == .toggleHidden })
    let pane = harness.makePane(at: harness.root)
    pane.includeHidden = false
    let off = entry.symbol(for: pane)
    pane.includeHidden = true
    XCTAssertNotEqual(entry.symbol(for: pane), off)
    let quickLook = BrowserToolbarItems.paletteCommands.first { $0.id == .quickLook }
    XCTAssertNotEqual(quickLook?.symbol, off, "not Quick Look's eye")
  }

  /// The toolbar keeps the values each item was built with: a button must
  /// read the window's active pane itself, or after a tab switch it watches
  /// the old pane for good (Cut stayed grey while a file was selected).
  func testButtonsFollowTheActivePane() async throws {
    try harness.file("a.txt")
    var cutEnabled: Bool?
    ToolbarCommandButton.onRender = { id, enabled in
      if id == .cut { cutEnabled = enabled }
    }
    let state = try await hostToolbar().state
    let rendered = await waitUntil { cutEnabled == false }
    XCTAssertTrue(rendered, "nothing selected: Cut is off")
    _ = state.newTab(startingAt: harness.root)
    await state.activePane.reloadAndWait()
    state.activePane.selection = Set(state.activePane.items.map(\.id))
    let followed = await waitUntil { cutEnabled == true }
    XCTAssertTrue(followed, "a file selected in the new tab's pane turns Cut on")
  }

  /// Each toolbar item that re-renders costs AppKit a rebuild of the item:
  /// switching between tabs that look the same must re-render no button.
  func testATabSwitchRendersOnlyButtonsWhoseLookChanged() async throws {
    try harness.file("a.txt")
    let state = try await hostToolbar().state
    let first = state.activeTab
    let second = state.newTab(startingAt: harness.root)
    await second.activePane.reloadAndWait()
    // One round trip first: the second tab's own load settles its looks.
    state.activate(first.id)
    state.activate(second.id)
    try await Task.sleep(for: .milliseconds(300))
    var rendered: [CommandID] = []
    ToolbarCommandButton.onRender = { id, _ in rendered.append(id) }
    state.activate(first.id)
    // Proves that nothing happens: the looks follow on the next turns.
    try await Task.sleep(for: .milliseconds(300))
    window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(rendered, [], "both tabs show the same folder, nothing selected")
    first.activePane.selection = Set(first.activePane.items.map(\.id))
    let cutOn = await waitUntil {
      window?.contentView?.layoutSubtreeIfNeeded()
      return rendered.contains(.cut)
    }
    XCTAssertTrue(cutOn, "a selection changes Cut's look")
    XCTAssertFalse(rendered.contains(.goBack), "Back looks the same")
  }

  func testUndoIsShortOnTheToolbarAndNamesTheOperationInItsTooltip() throws {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let pane = harness.makePane(at: harness.root)
    XCTAssertEqual(registry.title(for: .undo, pane: pane), String(localized: "Undo"))
    harness.undo.register(.create(title: "New Folder", [.of(try harness.file("a.txt"))]))
    XCTAssertEqual(registry.title(for: .undo), String(localized: "Undo"), "the label")
    let tooltip = toolbarTooltip(.undo, registry: registry, pane: pane)
    XCTAssertTrue(tooltip.hasPrefix(harness.undo.undoMenuTitle), tooltip)
    XCTAssertNotEqual(harness.undo.undoMenuTitle, String(localized: "Undo"))
  }
}
