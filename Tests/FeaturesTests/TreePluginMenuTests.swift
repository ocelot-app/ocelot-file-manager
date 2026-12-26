import XCTest

/// Which plugin commands a sidebar row's menu offers.
@MainActor
final class TreePluginMenuTests: TreeCommandTestCase {
  private func registry(commands: String) throws -> CommandRegistry {
    let plugins = try harness.dir("Plugins")
    let own = try harness.dir("menus", in: plugins)
    try """
    { "id": "dev.test.menus", "name": "Menus", "version": "0.1", "runtime": "javascript",
      "hostAPI": { "min": "0.9", "max": "1" }, "permissions": [], "commands": \(commands),
      "entry": "main.js" }
    """.write(to: own.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "".write(to: own.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    let catalog = PluginCatalog(
      pluginsDirectory: plugins,
      services: HostServices(notify: { _ in }, openURL: { _ in }, log: { _, _, _ in }))
    catalog.scan()
    catalog.setEnabled("dev.test.menus", true)
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    registry.registerPluginCommands(from: catalog)
    return registry
  }

  private func offered(
    _ registry: CommandRegistry, _ row: TreeSubject, _ pane: PaneModel
  ) -> [String] {
    let entries = SelectionMenuLayout.sections(registry: registry, pane: pane, tree: row)
      .flatMap { $0 }
    return registry.pluginCommands.filter { entries.contains(.command($0.id)) }
      .map { registry.title(for: $0.id, tree: row, pane: pane) }
  }

  func testOnlyCommandsForOneFolderAreOffered() async throws {
    let registry = try registry(
      commands: """
        [ { "id": "m.any", "title": "Any" },
          { "id": "m.two", "title": "Two", "availability": { "minSelection": 2 } },
          { "id": "m.images", "title": "Images",
            "availability": { "utTypes": ["public.image"] } } ]
        """)
    XCTAssertEqual(registry.pluginCommands.count, 3)
    let pane = await paneWithDecoy()
    XCTAssertEqual(offered(registry, try subject(folder), pane), ["Any"])
  }

  /// A plugin is handed paths, and an archive's entries have none on disk:
  /// the row decides, not what the pane shows.
  func testARowInsideAnArchiveIsNotOfferedToPlugins() async throws {
    let registry = try registry(commands: #"[ { "id": "m.any", "title": "Any" } ]"#)
    let archive = try harness.zip(place, as: "packed.zip")
    let pane = await harness.pane(at: shown)
    pane.navigate(to: PaneModel.enterURL(for: try subject(archive).item))
    await expect { pane.items.map(\.name) == ["Work"] }
    let inside = try XCTUnwrap(pane.items.first)
    let row = TreeSubject(item: inside, entry: PaneModel.enterURL(for: inside), role: .item)
    XCTAssertFalse(row.isOnDisk)
    XCTAssertEqual(offered(registry, row, pane), [])
    XCTAssertEqual(
      offered(registry, try subject(folder), pane), ["Any"],
      "a folder on disk, though the pane is inside an archive")
    let onDisk = await paneWithDecoy()
    XCTAssertEqual(offered(registry, row, onDisk), [])
  }
}
