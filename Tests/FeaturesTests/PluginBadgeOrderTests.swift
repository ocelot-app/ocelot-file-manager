import AppKit
import SwiftUI
import XCTest

/// An icon shows one badge: of the plugin whose column is nearest to Name, in
/// every view, also right after the user moved a column.
@MainActor
final class PluginBadgeOrderTests: XCTestCase {
  private static let alpha = "plugin:dev.test.alpha/mark"
  private static let beta = "plugin:dev.test.beta/mark"

  var harness: PaneHarness!
  var window: NSWindow?

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  func testTheColumnNearestToNameGivesTheBadge() async throws {
    let pane = try await paneWithTwoBadgePlugins()
    let both = try item("both.txt", in: pane)
    let onlyBeta = try item("beta.txt", in: pane)
    XCTAssertEqual(pane.badge(for: both)?.color, "red", "until moved, columns keep their order")
    XCTAssertEqual(pane.badge(for: onlyBeta)?.color, "green", "no value gives way to the next")

    pane.setColumnOrder([ColumnLayout.nameID, Self.beta, ColumnLayout.sizeID, Self.alpha])
    XCTAssertEqual(pane.visiblePluginColumns.map(\.id.rawValue).first, "dev.test.beta/mark")
    XCTAssertEqual(pane.badge(for: both)?.color, "green", "the moved column wins")

    let beta = try XCTUnwrap(pane.availableColumns.first { $0.id == Self.beta })
    pane.toggleColumn(beta)
    XCTAssertEqual(pane.badge(for: both)?.color, "red", "a hidden column has no badge")
  }

  /// The icon view and the gallery read `badge(for:)` in `body`: the move must reach them.
  func testMovingAColumnInvalidatesViewsThatReadTheBadge() async throws {
    let pane = try await paneWithTwoBadgePlugins()
    let both = try item("both.txt", in: pane)
    let changed = expectation(description: "a view that read the badge is told")
    withObservationTracking {
      _ = pane.badge(for: both)
    } onChange: {
      changed.fulfill()
    }
    pane.setColumnOrder([ColumnLayout.nameID, Self.beta, Self.alpha])
    await fulfillment(of: [changed], timeout: 1)
  }

  func testMovingAColumnRedrawsTheBadgesOfTheList() async throws {
    let pane = try await paneWithTwoBadgePlugins()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let size = NSSize(width: 900, height: 400)
    let root = HostedList(model: pane, registry: registry)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: root), size: size, styleMask: [.titled])
    let row = try XCTUnwrap(pane.items.firstIndex { $0.name == "both.txt" })
    let red = NSColor(TagColors.color(for: "red"))
    let green = NSColor(TagColors.color(for: "green"))
    let drawn = await waitUntil { self.badgeTint(row: row) == red }
    XCTAssertTrue(drawn, "the first column's badge: \(String(describing: badgeTint(row: row)))")

    pane.setColumnOrder([ColumnLayout.nameID, Self.beta, Self.alpha])
    let redrawn = await waitUntil { self.badgeTint(row: row) == green }
    XCTAssertTrue(redrawn, "the moved one's: \(String(describing: badgeTint(row: row)))")
  }

  // MARK: Helpers

  private func item(_ name: String, in pane: PaneModel) throws -> FileItem {
    try XCTUnwrap(pane.items.first { $0.name == name })
  }

  private func badgeTint(row: Int) -> NSColor? {
    guard let table = window?.contentView.flatMap(Self.table(in:)), row < table.numberOfRows,
      let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView
    else { return nil }
    let badge = cell.subviews.compactMap { $0 as? NSImageView }
      .first { $0 !== cell.imageView && !$0.isHidden }
    return badge?.contentTintColor
  }

  private static func table(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    for subview in view.subviews {
      if let table = table(in: subview) { return table }
    }
    return nil
  }

  /// A pane over `both.txt` and `beta.txt`; alpha marks the first one red, beta both green.
  private func paneWithTwoBadgePlugins() async throws -> PaneModel {
    let support = try harness.dir("Plugins")
    try writePlugin("alpha", in: support)
    try writePlugin("beta", in: support)
    let catalog = PluginCatalog(
      pluginsDirectory: support,
      services: HostServices(notify: { _ in }, openURL: { _ in }, log: { _, _, _ in }))
    catalog.runtimeFactory = { manifest, _, _ in
      manifest.id == "dev.test.alpha"
        ? MarkingPlugin(color: "red", marks: { $0.hasSuffix("both.txt") })
        : MarkingPlugin(color: "green", marks: { $0.hasSuffix(".txt") })
    }
    catalog.scan()
    catalog.setEnabled("dev.test.alpha", true)
    catalog.setEnabled("dev.test.beta", true)
    try harness.file("both.txt")
    try harness.file("beta.txt")

    let pane = harness.makePane(at: harness.root)
    pane.plugins = catalog
    // The catalog is weak in the pane; the test keeps it alive.
    addTeardownBlock { @MainActor in _ = catalog }
    await pane.reloadAndWait()
    let both = try item("both.txt", in: pane)
    let answered = await waitUntil {
      pane.visiblePluginColumns.count == 2
        && pane.visiblePluginColumns.allSatisfy { pane.pluginValue($0.id, for: both) != nil }
    }
    XCTAssertTrue(answered, "both plugins gave their values")
    return pane
  }

  private func writePlugin(_ name: String, in plugins: URL) throws {
    let folder = plugins.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try """
    { "id": "dev.test.\(name)", "name": "\(name)", "version": "0.1", "runtime": "javascript",
      "hostAPI": { "min": "0.9", "max": "1" }, "permissions": [], "commands": [],
      "entry": "main.js", "columns": [ { "id": "mark", "title": "Mark", "badge": true } ] }
    """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
  }
}

/// The list as the pane hosts it: the column ids are read in `body`, so a move updates it.
private struct HostedList: View {
  let model: PaneModel
  let registry: CommandRegistry

  var body: some View {
    FileTableView(model: model, registry: registry, columnIDs: model.visibleColumns.map(\.id))
  }
}

/// Answers with a badge of one colour for the paths it marks.
private struct MarkingPlugin: PluginRuntime {
  let color: String
  let marks: @Sendable (String) -> Bool

  func activate() async throws {}
  func execute(_ command: CommandID, context: CommandContext) async throws {}
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  {
    let marked = paths.filter(marks)
    return Dictionary(
      uniqueKeysWithValues: marked.map { ($0, .badge(symbol: "circle.fill", colorName: color)) })
  }
  func deactivate() async {}
}
