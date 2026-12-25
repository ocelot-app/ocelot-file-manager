import AppKit
import SwiftUI
import XCTest

/// An icon shows one badge: of the plugin whose column is nearest to Name, in
/// every view, also right after the user moved a column.
@MainActor
final class PluginBadgeOrderTests: XCTestCase {
  private let alpha = BadgePlugin("alpha", suffix: "both.txt", color: "red")
  private let beta = BadgePlugin("beta", suffix: ".txt", color: "green")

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

    pane.setColumnOrder([ColumnLayout.nameID, beta.layoutID, ColumnLayout.sizeID, alpha.layoutID])
    XCTAssertEqual(pane.visiblePluginColumns.first?.id, beta.column)
    XCTAssertEqual(pane.badge(for: both)?.color, "green", "the moved column wins")

    let beta = try XCTUnwrap(pane.availableColumns.first { $0.id == beta.layoutID })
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
    pane.setColumnOrder([ColumnLayout.nameID, beta.layoutID, alpha.layoutID])
    await fulfillment(of: [changed], timeout: 1)
  }

  func testMovingAColumnRedrawsTheBadgesOfTheList() async throws {
    let pane = try await paneWithTwoBadgePlugins()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let size = NSSize(width: 900, height: 400)
    let root = FileListView(model: pane)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: root), size: size, styleMask: [.titled])
    let row = try XCTUnwrap(pane.items.firstIndex { $0.name == "both.txt" })
    let red = NSColor(TagColors.color(for: "red"))
    let green = NSColor(TagColors.color(for: "green"))
    let drawn = await waitUntil { self.badgeTint(row: row) == red }
    XCTAssertTrue(drawn, "the first column's badge: \(String(describing: badgeTint(row: row)))")

    pane.setColumnOrder([ColumnLayout.nameID, beta.layoutID, alpha.layoutID])
    let redrawn = await waitUntil { self.badgeTint(row: row) == green }
    XCTAssertTrue(redrawn, "the moved one's: \(String(describing: badgeTint(row: row)))")
  }

  // MARK: Helpers

  private func item(_ name: String, in pane: PaneModel) throws -> FileItem {
    try XCTUnwrap(pane.items.first { $0.name == name })
  }

  private func badgeTint(row: Int) -> NSColor? { HostedTable.badgeTint(row: row, in: window) }

  /// A pane over `both.txt` and `beta.txt`; alpha marks the first one red, beta both green.
  private func paneWithTwoBadgePlugins() async throws -> PaneModel {
    let catalog = try harness.catalog(of: [alpha, beta])
    // The catalog is weak in the pane; the test keeps it alive.
    addTeardownBlock { @MainActor in _ = catalog }
    try harness.file("both.txt")
    try harness.file("beta.txt")

    let pane = harness.makePane(at: harness.root)
    pane.plugins = catalog
    await pane.reloadAndWait()
    let both = try item("both.txt", in: pane)
    let answered = await waitUntil {
      pane.visiblePluginColumns.count == 2
        && pane.visiblePluginColumns.allSatisfy { pane.pluginValue($0.id, for: both) != nil }
    }
    XCTAssertTrue(answered, "both plugins gave their values")
    return pane
  }
}
