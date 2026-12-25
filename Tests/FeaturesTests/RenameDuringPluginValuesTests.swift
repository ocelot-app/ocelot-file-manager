import AppKit
import SwiftUI
import XCTest

/// A plugin's values that land while a name is being typed leave the field
/// open with the text typed so far, in every view with a name field.
@MainActor
final class RenameDuringPluginValuesTests: XCTestCase {
  /// Long enough for SwiftUI to redraw the view after the values changed.
  private static let redraw = Duration.milliseconds(300)

  private let plugin = BadgePlugin("marks", suffix: ".txt", color: "red")
  var harness: PaneHarness!
  var window: NSWindow?

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  func testTheListKeepsTheName() async throws {
    try await checkTheNameStays { FileListView(model: $0) }
  }

  func testTheIconViewKeepsTheName() async throws {
    try await checkTheNameStays { FileGridView(model: $0) }
  }

  func testTheGalleryKeepsTheName() async throws {
    try await checkTheNameStays { GalleryView(model: $0) }
  }

  func testTheListSortedByThePluginColumnKeepsTheName() async throws {
    try await checkTheNameStays(sorted: true) { FileListView(model: $0) }
  }

  func testTheIconViewSortedByThePluginColumnKeepsTheName() async throws {
    try await checkTheNameStays(sorted: true) { FileGridView(model: $0) }
  }

  func testTheGallerySortedByThePluginColumnKeepsTheName() async throws {
    try await checkTheNameStays(sorted: true) { GalleryView(model: $0) }
  }

  func testTheRenamedRowOfTheListShowsTheNewValuesAfterEscape() async throws {
    let (pane, catalog) = try await host { FileListView(model: $0) }
    let row = try await typeName(in: pane)
    await landValues("green", in: pane, from: catalog)
    try await Task.sleep(for: Self.redraw)
    let editor = try XCTUnwrap(window?.firstResponder as? NSTextView)
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertNil(pane.renamingID, "Escape ends the rename")
    let green = NSColor(TagColors.color(for: "green"))
    let drawn = await waitUntil { HostedTable.badgeTint(row: row, in: self.window) == green }
    XCTAssertTrue(drawn, "the row left alone during the rename catches up")
  }

  // MARK: Helpers

  private func checkTheNameStays<Content: View>(
    sorted: Bool = false, @ViewBuilder _ view: (PaneModel) -> Content
  ) async throws {
    let (pane, catalog) = try await host(view)
    if sorted {
      pane.pluginSort = (plugin.column, true)
      try await Task.sleep(for: Self.redraw)
    }
    try await typeName(in: pane)
    let renamed = pane.renamingID
    await landValues("green", in: pane, from: catalog)
    try await Task.sleep(for: Self.redraw)
    XCTAssertEqual(pane.renamingID, renamed, "the rename goes on")
    XCTAssertEqual(editedText, "half", "the text typed so far is still in the field")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("a.txt").path),
      "the half-typed name is not given to the file")
    pane.cancelRename()
  }

  func testANewOrderWaitsForTheEndOfTheRename() async throws {
    let catalog = try harness.catalog(of: [plugin])
    try harness.file("a.txt")
    try harness.file("b.txt")
    let pane = harness.makePane(at: harness.root)
    pane.plugins = catalog
    await pane.reloadAndWait()
    let answered = await waitUntil { self.color(in: pane) == "red" }
    XCTAssertTrue(answered)
    pane.pluginSort = (plugin.column, true)
    try await Task.sleep(for: Self.redraw)
    pane.selection = Set(pane.items.filter { $0.name == "a.txt" }.map(\.id))
    pane.beginRename()
    XCTAssertNotNil(pane.renamingID)

    let version = pane.itemsVersion
    await landValues("green", in: pane, from: catalog)
    try await Task.sleep(for: Self.redraw)
    XCTAssertEqual(pane.itemsVersion, version, "the listing stays as it is while a name is typed")
    pane.cancelRename()
    let sorted = await waitUntil { pane.itemsVersion != version }
    XCTAssertTrue(sorted, "and is sorted by the new values after it")
  }

  private func host<Content: View>(@ViewBuilder _ view: (PaneModel) -> Content) async throws
    -> (PaneModel, PluginCatalog)
  {
    let catalog = try harness.catalog(of: [plugin])
    try harness.file("a.txt")
    try harness.file("b.txt")
    let pane = harness.makePane(at: harness.root)
    pane.plugins = catalog
    await pane.reloadAndWait()
    let answered = await waitUntil { self.color(in: pane) == "red" }
    XCTAssertTrue(answered, "the plugin gave its first values")

    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let size = NSSize(width: 900, height: 500)
    let root = view(pane)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: root), size: size, styleMask: [.titled])
    try await Task.sleep(for: Self.redraw)  // lazy cells are laid out
    return (pane, catalog)
  }

  /// Starts renaming `a.txt` and types "half" over its whole name; returns its row.
  @discardableResult
  private func typeName(in pane: PaneModel) async throws -> Int {
    let row = try XCTUnwrap(pane.items.firstIndex { $0.name == "a.txt" })
    pane.selection = [pane.items[row].id]
    pane.beginRename()
    let ready = await waitUntil { self.editedText == "a.txt" }
    XCTAssertTrue(ready, "the name field takes the keyboard")
    let editor = try XCTUnwrap(window?.firstResponder as? NSTextView)
    editor.insertText("half", replacementRange: NSRange(location: 0, length: 5))
    XCTAssertEqual(editedText, "half")
    return row
  }

  private var editedText: String? {
    guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else {
      return nil
    }
    return editor.string
  }

  private func color(in pane: PaneModel) -> String? {
    guard let item = pane.items.first(where: { $0.name == "a.txt" }) else { return nil }
    return pane.badge(for: item)?.color
  }

  /// What `refreshWhenChanged` does: the cached values are dropped and the pane asks again.
  private func landValues(_ color: String, in pane: PaneModel, from catalog: PluginCatalog) async {
    plugin.answer.color = color
    await catalog.columnsWentStale([plugin.column])
    pane.refreshPluginColumns()
    let landed = await waitUntil { self.color(in: pane) == color }
    XCTAssertTrue(landed, "the plugin gave its new values")
  }
}
