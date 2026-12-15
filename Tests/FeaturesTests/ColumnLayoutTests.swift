import AppKit
import XCTest

/// The list's columns, per folder: layout, header
/// menu, Permissions, sort fallback, plugin columns that are hidden are never
/// asked, width shares.
@MainActor
final class ColumnLayoutTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func column(_ id: String) throws -> ColumnLayout.Column {
    try XCTUnwrap(ColumnLayout.builtins.first { $0.id == id })
  }

  private func pane() async -> PaneModel {
    await harness.pane()
  }

  func testDefaultsTogglesOrderAndShares() throws {
    let layout = ColumnLayout()
    XCTAssertEqual(
      layout.visibleColumns(among: ColumnLayout.builtins).map(\.id),
      ["size", "modified", "kind", "tags"],
      "Tags on; dates besides Modified, Owner and Permissions off by default")
    XCTAssertFalse(
      layout.ordered(ColumnLayout.builtins).contains { $0.id == ColumnLayout.nameID },
      "Name is never in the menu")

    layout.toggle(try column(ColumnLayout.permissionsID))
    layout.toggle(try column("kind"))
    layout.setOrder(["name", "permissions", "size", "modified", "kind"])
    // out of range: ignored
    layout.setShares(["size": 0.2, "name": 0.5, "modified": 5, "kind": .nan])
    let copy = ColumnLayout(layout.state)
    XCTAssertEqual(
      copy.visibleColumns(among: ColumnLayout.builtins).map(\.id),
      ["permissions", "size", "modified", "tags"])
    XCTAssertEqual(copy.share(for: "size"), 0.2)
    XCTAssertEqual(copy.share(for: "name"), 0.5, "Name has a share too")
    XCTAssertNil(copy.share(for: "modified"))
    XCTAssertNil(copy.share(for: "kind"))

    copy.replace(with: FolderView.Columns())
    XCTAssertEqual(
      copy.visibleColumns(among: ColumnLayout.builtins).map(\.id),
      ["size", "modified", "kind", "tags"])
  }

  func testSharesBecomePointsAndBack() {
    XCTAssertEqual(
      ColumnLayout.widths(shares: [0.5, 0.25, 0.25], minimums: [160, 70, 110], available: 800),
      [400, 200, 200])
    XCTAssertEqual(
      ColumnLayout.widths(shares: [0.5, 0.25, 0.25], minimums: [160, 70, 110], available: 300),
      [160, 75, 110],
      "never below a column's minimum: the list scrolls sideways instead")
    XCTAssertEqual(ColumnLayout.shares(widths: ["size": 200], available: 800), ["size": 0.25])
    XCTAssertEqual(ColumnLayout.shares(widths: ["size": 200], available: 0), [:])
  }

  func testNewColumnsJoinAtTheEndAndStoredStateStaysSmall() {
    let layout = ColumnLayout()
    layout.setOrder(["kind", "gone.plugin", "size"])
    let plugin = ColumnLayout.Column(
      id: "plugin:git", title: "Git", group: "Git Status", defaultVisible: true)
    XCTAssertEqual(
      layout.ordered(ColumnLayout.builtins + [plugin]).map(\.id),
      [
        "kind", "size", "modified", "created", "added", "accessed", "tags", "owner", "permissions",
        "plugin:git",
      ],
      "arranged ids first, unknown ones skipped, new ones appended in their natural order")
    let hidden = ColumnLayout.Column(
      id: "plugin:quiet", title: "Quiet", group: "Q", defaultVisible: false)
    XCTAssertFalse(layout.isVisible(hidden), "a plugin may ask to start hidden")

    for index in 0..<(ColumnLayout.maxStoredColumns + 30) {
      layout.toggle(
        ColumnLayout.Column(id: "plugin:c\(index)", title: "C", group: "G", defaultVisible: true))
    }
    layout.toggle(
      ColumnLayout.Column(
        id: String(repeating: "x", count: ColumnLayout.maxIDLength + 1), title: "X", group: nil,
        defaultVisible: true))
    XCTAssertLessThanOrEqual(layout.state.visibility.count, ColumnLayout.maxStoredColumns)
    XCTAssertFalse(layout.state.visibility.keys.contains { $0.count > ColumnLayout.maxIDLength })
  }

  func testShowingPermissionsReadsTheModesAndHidingTheSortColumnFallsBackToName() async throws {
    let file = try harness.file("doc.txt")
    XCTAssertEqual(lchmod(file.path, 0o640), 0)
    let pane = await pane()
    XCTAssertNil(pane.item(withID: file.path)?.posixMode, "not read while the column is hidden")

    pane.toggleColumn(try column(ColumnLayout.permissionsID))
    let read = await waitUntil { pane.item(withID: file.path)?.posixMode == 0o640 }
    XCTAssertTrue(read, "turning the column on re-lists once with the modes")
    XCTAssertEqual(
      FileTableView.Coordinator.permissionsText(try XCTUnwrap(pane.item(withID: file.path))),
      "rw-r-----")

    pane.setSort(field: .size)
    pane.toggleColumn(try column("size"))
    XCTAssertEqual(pane.sortSpec.field, .name, "never sorted by a column that is not shown")
  }

  func testTheTagsColumnShowsTextTagsAndSortsByThem() async throws {
    let tagged = try harness.file("b-report.txt")
    try TagService.write(tagged, tags: ["Red", "Project X"])
    try harness.file("a-plain.txt")
    XCTAssertTrue(ColumnLayout().isVisible(try column(ColumnLayout.tagsID)), "on by default")
    let pane = await pane()
    XCTAssertTrue(pane.visibleColumns.contains { $0.id == ColumnLayout.tagsID })
    let item = try XCTUnwrap(pane.item(withID: tagged.path))
    XCTAssertEqual(
      SortSpec.tagsText(FinderTags.textTags(item.tagNames)), "Project X", "colour tags are not text"
    )

    pane.setSort(field: .tags)  // sorting runs off the main actor
    let sorted = await waitUntil { pane.items.map(\.name) == ["b-report.txt", "a-plain.txt"] }
    XCTAssertTrue(sorted, "items with text tags first: \(pane.items.map(\.name))")
    pane.toggleColumn(try column(ColumnLayout.tagsID))
    XCTAssertEqual(pane.sortSpec.field, .name, "hiding Tags drops the tag sort")
  }

  func testOwnerAndDateColumnsAreReadOnlyWhileShown() async throws {
    let file = try harness.file("doc.txt")
    let pane = await pane()
    let before = try XCTUnwrap(pane.item(withID: file.path))
    XCTAssertEqual(
      before.details, ItemDetails(), "nothing extra is read while the columns are hidden")
    XCTAssertNotNil(before.created, "Date Created comes with every listing")

    pane.toggleColumn(try column(ColumnLayout.ownerID))
    pane.toggleColumn(try column(ColumnLayout.addedID))
    pane.toggleColumn(try column(ColumnLayout.accessedID))
    let read = await waitUntil {
      let details = pane.item(withID: file.path)?.details
      return details?.owner == NSUserName() && details?.added != nil && details?.accessed != nil
    }
    XCTAssertTrue(
      read,
      "turning the columns on re-lists once with what they show: \(String(describing: pane.item(withID: file.path)?.details))"
    )

    pane.setSort(field: .owner)
    pane.toggleColumn(try column(ColumnLayout.ownerID))
    XCTAssertEqual(pane.sortSpec.field, .name, "hiding Owner drops the owner sort")
  }

  func testTheHeaderMenuListsColumnsWithCheckmarksAndFolderViewCommands() throws {
    let pane = harness.makePane(at: harness.root)
    let layout = pane.columnLayout
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let coordinator = FileTableView.Coordinator(model: pane, registry: registry)
    let menu = coordinator.makeHeaderMenu()
    coordinator.menuNeedsUpdate(menu)
    let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    let expected = [
      "Size", "Date Modified", "Date Created", "Date Added", "Date Accessed", "Kind", "Tags",
      "Owner",
      "Permissions", "Reset This Folder to Default", "Apply to All Folders…",
    ]
    .map { String(localized: String.LocalizationValue($0)) }
    XCTAssertEqual(titles, expected)
    XCTAssertFalse(titles.contains(String(localized: "Name")))
    XCTAssertEqual(menu.items.first { $0.title == String(localized: "Permissions") }?.state, .off)
    XCTAssertEqual(menu.items.first { $0.title == String(localized: "Size") }?.state, .on)

    let permissions = try XCTUnwrap(
      menu.items.first { $0.title == String(localized: "Permissions") })
    coordinator.toggleColumnClicked(permissions)
    XCTAssertTrue(
      layout.isVisible(try column(ColumnLayout.permissionsID)), "the item toggles the column")
    let reset = try XCTUnwrap(
      menu.items.first { $0.title == String(localized: "Reset This Folder to Default") })
    XCTAssertFalse(reset.isEnabled, "a pane without folder views has nothing to reset")
  }

  func testSearchResultsShowWhere() throws {
    let item = FileItem(
      url: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Projects/a.txt"),
      isDirectory: false)
    XCTAssertEqual(FileTableView.Coordinator.whereText(item), "~/Projects")
    XCTAssertEqual(
      FileTableView.Coordinator.pluginText(.number(1_234), type: .size),
      Formatters.fileSize.string(fromByteCount: 1_234))
    XCTAssertEqual(FileTableView.Coordinator.pluginText(.number(3), type: .number), 3.0.formatted())
  }

  func testHiddenPluginColumnsAreNeverAsked() async throws {
    let plugins = harness.root.appendingPathComponent("Plugins", isDirectory: true)
    let folder = plugins.appendingPathComponent("cols", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try """
    { "id": "dev.test.cols", "name": "Cols", "version": "0.1", "runtime": "javascript",
      "hostAPI": { "min": "0.9", "max": "1" }, "permissions": [], "commands": [], "entry": "main.js",
      "columns": [ { "id": "c.shown", "title": "Shown" }, { "id": "c.quiet", "title": "Quiet", "defaultVisible": false } ] }
    """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    let catalog = PluginCatalog(
      pluginsDirectory: plugins,
      services: HostServices(notify: { _, _, _ in }, openURL: { _ in }, log: { _, _, _ in }))
    let asked = AskedColumns()
    catalog.runtimeFactory = { _, _, _ in asked }
    catalog.scan()
    catalog.setEnabled("dev.test.cols", true)
    try harness.file("x.txt")

    let pane = harness.makePane(at: harness.root)
    pane.plugins = catalog
    await pane.reloadAndWait()
    let shown = await waitUntil { asked.columns.contains("c.shown") }
    XCTAssertTrue(shown)
    XCTAssertFalse(
      asked.columns.contains("c.quiet"), "a column that starts hidden costs the plugin nothing")
    XCTAssertEqual(
      pane.visibleColumns.map(\.id).filter { $0.hasPrefix(PaneModel.pluginColumnPrefix) },
      ["plugin:dev.test.cols/c.shown"],
      "a plugin column is known by its owner too")

    let quiet = try XCTUnwrap(
      pane.availableColumns.first { $0.id == "plugin:dev.test.cols/c.quiet" })
    XCTAssertEqual(quiet.group, "Cols", "listed under its plugin in the menu")
    pane.toggleColumn(quiet)
    let askedNow = await waitUntil { asked.columns.contains("c.quiet") }
    XCTAssertTrue(askedNow, "shown → asked")
  }
}

/// Records which columns a plugin was asked for.
private final class AskedColumns: PluginRuntime, @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var asked: Set<String> = []
  var columns: Set<String> {
    lock.lock()
    defer { lock.unlock() }
    return asked
  }
  func activate() async throws {}
  func execute(_ command: CommandID, context: CommandContext) async throws {}
  private func record(_ column: ColumnID) {
    lock.lock()
    asked.insert(column.rawValue)
    lock.unlock()
  }
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  {
    record(column)
    return [:]
  }
  func deactivate() async {}
}
