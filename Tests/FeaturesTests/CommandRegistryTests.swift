import XCTest

@MainActor
final class CommandRegistryTests: XCTestCase {
  private var harness: PaneHarness!

  override func setUp() async throws {
    harness = try PaneHarness()
  }

  override func tearDown() async throws {
    harness.tearDown()
  }

  /// A plugin catalog with one enabled plugin whose commands are `commands` (manifest JSON).
  private func catalog(commands: String) throws -> PluginCatalog {
    let plugins = harness.root.appendingPathComponent("Plugins", isDirectory: true)
    let folder = plugins.appendingPathComponent("menus", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try """
    { "id": "dev.test.menus", "name": "Menus", "version": "0.1", "runtime": "javascript",
      "hostAPI": { "min": "0.9", "max": "1" }, "permissions": [], "commands": \(commands),
      "entry": "main.js" }
    """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    let catalog = PluginCatalog(
      pluginsDirectory: plugins,
      services: HostServices(notify: { _, _, _ in }, openURL: { _ in }, log: { _, _, _ in }))
    catalog.scan()
    catalog.setEnabled("dev.test.menus", true)
    return catalog
  }

  func testTheEmptyAreaMenuOffersPluginCommandsThatNeedNoSelection() async throws {
    let catalog = try catalog(
      commands: """
        [ { "id": "m.folder", "title": "For the Folder", "availability": { "minSelection": 0 } },
          { "id": "m.files", "title": "For Files" },
          { "id": "m.menu", "title": "In the Plugins Menu", "placement": "pluginsMenu",
            "availability": { "minSelection": 0 } } ]
        """)
    let registry = CommandRegistry()
    registry.registerPluginCommands(from: catalog)
    XCTAssertEqual(registry.pluginCommands.count, 3, "every command is registered")

    XCTAssertEqual(
      registry.backgroundPluginCommands.map(\.id),
      [PluginCatalog.qualifiedCommandID(plugin: "dev.test.menus", command: CommandID("m.folder"))])
    let pane = await harness.pane()
    XCTAssertTrue(
      registry.isEnabled(
        registry.backgroundPluginCommands[0].id, pane: pane, selection: []),
      "enabled on the empty area of a folder on disk")
  }

  /// A registry with the built-ins, as the app has it.
  private func builtins() -> CommandRegistry {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    return registry
  }

  private func shown(
    _ registry: CommandRegistry, _ section: CommandSection, _ pane: PaneModel
  ) -> [CommandID] {
    registry.contextCommands(in: section, pane: pane, selection: pane.selectedItems).map(\.id)
  }

  func testAPassingStateDimsACommandInsteadOfHidingIt() async throws {
    let text = try harness.file("a.txt")
    let registry = builtins()
    let pane = await harness.pane()
    pane.selection = [text.path]
    pane.isMutating = true
    defer { pane.isMutating = false }
    for id in [CommandID.moveToTrash, .rename, .cut, .open] {
      XCTAssertTrue(registry.isApplicable(id, pane: pane), "\(id.rawValue) stays in the menu")
      XCTAssertFalse(
        registry.isEnabled(id, pane: pane), "\(id.rawValue) waits for the change in progress")
    }
  }

  /// What the context menu shows for an archive entry is pinned in
  /// SelectionMenuLayoutTests; these are the menu-bar commands.
  func testAnArchiveEntryDimsTheFileMenuCommandsThatNeedADisk() async throws {
    let src = try harness.dir("src")
    try harness.file("a.txt", in: src)
    let zip = try harness.zip(src, as: "x.zip")
    let registry = builtins()
    let pane = await harness.pane()
    pane.navigate(to: ArchiveURL.root(of: zip))
    let listed = await waitUntil { !pane.isLoading && !pane.items.isEmpty }
    XCTAssertTrue(listed)
    pane.selection = [try XCTUnwrap(pane.items.first).id]

    XCTAssertFalse(registry.isEnabled(.duplicate, pane: pane), "File ▸ Duplicate")
    XCTAssertFalse(registry.isEnabled(.showInFinder, pane: pane), "File ▸ Show in Finder")
  }

  func testShowInFinderIsInTheFileMenuButNotInTheContextMenu() async throws {
    let file = try harness.file("a.txt")
    let registry = builtins()
    let pane = await harness.pane()
    pane.selection = [file.standardizedFileURL.path]
    XCTAssertEqual(pane.selectedItems.count, 1)
    for section in CommandSection.allCases {
      XCTAssertFalse(shown(registry, section, pane).contains(.showInFinder), "\(section)")
    }
    XCTAssertTrue(registry.isEnabled(.showInFinder, pane: pane), "File ▸ Show in Finder")
  }

  func testDuplicateIsInTheFileMenuButNotInTheContextMenu() async throws {
    let file = try harness.file("a.txt")
    let registry = builtins()
    let pane = await harness.pane()
    pane.selection = [file.standardizedFileURL.path]
    XCTAssertEqual(pane.selectedItems.count, 1)
    for section in CommandSection.allCases {
      XCTAssertFalse(shown(registry, section, pane).contains(.duplicate), "\(section)")
    }
    XCTAssertTrue(registry.isEnabled(.duplicate, pane: pane), "File ▸ Duplicate")
    XCTAssertEqual(registry.shortcut(for: .duplicate)?.display, "⌘D")
  }

  func testAPluginCommandForOtherTypesIsLeftOut() async throws {
    let catalog = try catalog(
      commands: """
        [ { "id": "m.images", "title": "For Images",
            "availability": { "utTypes": ["public.image"] } } ]
        """)
    let registry = CommandRegistry()
    registry.registerPluginCommands(from: catalog)
    let text = try harness.file("a.txt")
    let image = try harness.file("b.png")
    let pane = await harness.pane()

    pane.selection = [text.path]
    XCTAssertEqual(shown(registry, .extensions, pane), [])
    pane.selection = [image.path]
    XCTAssertEqual(shown(registry, .extensions, pane).count, 1)
  }
}
