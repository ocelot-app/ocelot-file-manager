import AppKit
import SwiftUI
import XCTest

/// The sidebar tree in a real list: folding a row with expanded rows inside
/// it, some of them never on screen. A crash here ends the test process.
@MainActor
final class SidebarTreeCollapseTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?

  /// Enough folders per level that the expanded chain runs past a short list.
  private let foldersPerLevel = 40
  private let listSize = NSSize(width: 240, height: 200)

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    window?.close()
    window = nil
    harness.tearDown()
  }

  /// The shape of the sidebar: several roots, a selection that may sit inside a branch.
  private struct TreeList: View {
    let root: TreeNode
    let pane: PaneModel
    let sidebar: SidebarModel
    @State var selection: String?

    var body: some View {
      List(selection: $selection) {
        Text("Above").tag("above")
        TreeRowView(node: root, pane: pane, sidebar: sidebar)
        Text("Below").tag("below")
      }
      .listStyle(.sidebar)
    }
  }

  /// Three nested levels of folders; returns the innermost folder of the
  /// chain through folder `through` of each level.
  private func makeTree(through: Int) throws -> URL {
    var parent = harness.root
    for level in 1...3 {
      for index in 1...foldersPerLevel {
        try FileManager.default.createDirectory(
          at: parent.appendingPathComponent(
            String(format: "level%d-%02d", level, index), isDirectory: true),
          withIntermediateDirectories: true)
      }
      parent = parent.appendingPathComponent(
        String(format: "level%d-%02d", level, through), isDirectory: true)
    }
    return parent
  }

  private func hostTree(_ root: TreeNode, selecting selection: String? = nil) async {
    let pane = await harness.pane()
    let sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    let list = TreeList(root: root, pane: pane, sidebar: sidebar, selection: selection)
      .defaultAppStorage(harness.settings)
      .frame(width: listSize.width, height: listSize.height)
    window = hostOffScreen(NSHostingView(rootView: list), size: listSize, styleMask: [.titled])
  }

  private func settle() async throws {
    try await Task.sleep(for: .milliseconds(400))
    window?.contentView?.layoutSubtreeIfNeeded()
  }

  private func makeRoot() -> TreeNode {
    TreeNode(
      url: harness.root, name: "root", loader: TreeLoader(registry: harness.providers) { false },
      pool: TreeWatcherPool())
  }

  private func expandedInside(_ node: TreeNode) -> [TreeNode] {
    (node.children ?? []).flatMap { ($0.isExpanded ? [$0] : []) + expandedInside($0) }
  }

  /// The chain opens as it does at launch, then the root folds as a click does.
  private func foldAfterReveal(through: Int, selected: Bool) async throws {
    let inner = try makeTree(through: through)
    let root = makeRoot()
    await hostTree(root, selecting: selected ? inner.standardizedFileURL.path : nil)
    _ = await root.reveal(inner)
    try await settle()
    XCTAssertFalse(expandedInside(root).isEmpty)
    root.setExpanded(false)
    let folded = await waitUntil { !root.isExpanded }
    XCTAssertTrue(folded)
    XCTAssertEqual(expandedInside(root).map(\.id), [], "the branches inside fold first")
    try await settle()
  }

  func testFoldingOverAChainThatNeverCameOnScreen() async throws {
    try await foldAfterReveal(through: foldersPerLevel, selected: false)
  }

  func testFoldingOverAChainOffScreenWithItsRowSelected() async throws {
    try await foldAfterReveal(through: foldersPerLevel, selected: true)
  }

  func testFoldingOverAChainOnScreen() async throws {
    try await foldAfterReveal(through: 1, selected: true)
  }

  func testFoldingWhileTheChainStillExpands() async throws {
    let inner = try makeTree(through: foldersPerLevel)
    let root = makeRoot()
    await hostTree(root, selecting: inner.standardizedFileURL.path)
    let reveal = Task { await root.reveal(inner) }
    try await Task.sleep(for: .milliseconds(30))
    root.setExpanded(false)
    _ = await reveal.value
    try await settle()
    root.setExpanded(true)
    try await settle()
    root.setExpanded(false)
    let folded = await waitUntil { !root.isExpanded }
    XCTAssertTrue(folded)
    try await settle()
  }

  func testOpeningARowAgainStopsItsFold() async throws {
    let inner = try makeTree(through: 1)
    let root = makeRoot()
    await hostTree(root)
    _ = await root.reveal(inner)
    try await settle()
    root.setExpanded(false)
    root.setExpanded(true)
    try await settle()
    XCTAssertTrue(root.isExpanded, "the later click wins")
  }

  func testARowWithNothingExpandedInsideFoldsAtOnce() async throws {
    let root = makeRoot()
    root.setExpanded(true)
    _ = await root.loadedChildren()
    root.setExpanded(false)
    XCTAssertFalse(root.isExpanded)
  }
}
