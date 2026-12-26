import AppKit
import SwiftUI
import XCTest

/// Properties on a sidebar row: the panel shows the user's last choice, the
/// row or the pane, and what it changes is the item it names.
@MainActor
final class TreePropertiesTests: XCTestCase {
  private var harness: PaneHarness!
  private var registry: CommandRegistry!
  private var window: WindowState!
  private var sidebar: SidebarModel!
  private var decoy: URL!
  private var folder: URL!
  private var place: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let shown = try harness.dir("shown")
    decoy = try harness.file("decoy.txt", in: shown)
    try harness.file("other.txt", in: shown)
    place = try harness.dir("place")
    folder = try harness.dir("Work", in: place)
    window = WindowState(startURL: shown) { [harness] url in harness!.makePane(at: url) }
    sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    window.sidebar = sidebar
    harness.undo.onDidRename = { [weak window] old, new in
      window?.itemRenamed(from: old, to: new)
    }
    await pane.reloadAndWait()
    pane.selection = [decoy.path]
  }

  override func tearDown() async throws {
    window.retire()
    sidebar.retire()
    harness.tearDown()
  }

  private var pane: PaneModel { window.activePane }

  private func row(_ url: URL) -> TreeSubject {
    sidebar.subject(at: url, name: url.lastPathComponent, role: .item)
  }

  private func openOnRow() {
    registry.perform(.getInfo, tree: row(folder), pane: pane)
  }

  private func expect(
    file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool
  ) async {
    let met = await waitUntil { condition() }
    XCTAssertTrue(met, "the expected state never came", file: file, line: line)
  }

  // MARK: The last choice wins

  func testTheRowIsShownAndThePaneStaysAsItWas() {
    openOnRow()
    XCTAssertTrue(window.inspectorPresented)
    XCTAssertEqual(window.inspectedRow?.item.name, "Work")
    XCTAssertEqual(pane.selection, [decoy.path])
    openOnRow()
    XCTAssertTrue(window.inspectorPresented, "the same row again does not close it")
  }

  func testAChoiceInThePaneBringsThePanelBack() {
    openOnRow()
    pane.selection = [pane.items.first { $0.name == "other.txt" }?.id ?? ""]
    XCTAssertNil(window.inspectedRow)
    XCTAssertTrue(window.inspectorPresented)
  }

  func testNavigatingAndSwitchingTabsBringItBack() async {
    openOnRow()
    pane.navigate(to: place)
    XCTAssertNil(window.inspectedRow)
    openOnRow()
    window.newTab(startingAt: place)
    XCTAssertNil(window.inspectedRow)
  }

  func testABackgroundReloadLeavesTheRow() async throws {
    openOnRow()
    try FileManager.default.removeItem(at: decoy)
    await pane.reloadAndWait()
    XCTAssertEqual(pane.selection, [], "the vanished item is no longer selected")
    XCTAssertEqual(window.inspectedRow?.item.name, "Work")
  }

  func testPropertiesInThePanesMenuSwitchFirstAndCloseNext() {
    openOnRow()
    XCTAssertTrue(window.takePropertiesFromRow())
    XCTAssertTrue(window.inspectorPresented)
    XCTAssertFalse(window.takePropertiesFromRow(), "now it shows the pane: the command closes it")
  }

  func testClosingForgetsTheRow() {
    openOnRow()
    window.toggleInspector()
    XCTAssertFalse(window.inspectorPresented)
    window.toggleInspector()
    XCTAssertNil(window.inspectedRow)
  }

  // MARK: The item changes

  func testTheRowFollowsARenameAndItsUndo() async throws {
    openOnRow()
    pane.renameTreeItem(row(folder), to: "Projects")
    await expect { self.window.inspectedRow?.item.name == "Projects" && !self.pane.isMutating }
    await harness.undo.undo()
    XCTAssertEqual(window.inspectedRow?.item.name, "Work")
    XCTAssertEqual(window.inspectedRow?.item.url.path, folder.path)
  }

  func testATrashedRowLeavesThePanel() async throws {
    pane.asksBeforeTrash = { false }
    openOnRow()
    pane.requestTrash(of: row(folder))
    await expect { self.window.inspectedRow == nil }
    XCTAssertTrue(window.inspectorPresented)
    XCTAssertEqual(pane.selection, [decoy.path])
  }

  func testARowAnotherAppTookAwayLeavesThePanel() async throws {
    openOnRow()
    try await Task.sleep(for: .milliseconds(100))  // the watch starts a moment after it is made
    try FileManager.default.moveItem(at: folder, to: place.appendingPathComponent("Elsewhere"))
    let left = await waitUntil(watchEventDeadline) { self.window.inspectedRow == nil }
    XCTAssertTrue(left)
    XCTAssertTrue(window.inspectorPresented)
  }

  func testClosingTheTabBringsThePanelBack() {
    window.newTab(startingAt: place)
    openOnRow()
    XCTAssertNotNil(window.inspectedRow)
    window.close(window.activeTab)
    XCTAssertNil(window.inspectedRow)
  }

  // MARK: Tags

  /// The first menu may open before the tags were read: "not read" must not
  /// be taken for "none", or a set tag would be set again instead of cleared.
  func testATagTheRowHasIsClearedThoughItWasNeverRead() async throws {
    try TagService.write(folder, tags: ["Red", "Mine"])
    try TagService.write(decoy, tags: ["Blue"])
    let unread = row(folder)
    XCTAssertNil(unread.facts)
    pane.toggleTag("Red", onTreeItem: unread)
    let done = await waitUntil(tagWriteDeadline) {
      self.sidebar.current(unread).facts?.tags == ["Mine"]
    }
    XCTAssertTrue(done)
    var fresh: URL = decoy
    fresh.removeAllCachedResourceValues()
    XCTAssertEqual(try TagService.read(fresh), ["Blue"])
  }

  func testReadingFactsAnswersForTheRowsFolders() async throws {
    try TagService.write(folder, tags: ["Green"])
    let subject = row(folder)
    await sidebar.readFacts(of: subject).value
    let facts = try XCTUnwrap(sidebar.current(subject).facts)
    XCTAssertEqual(facts.tags, ["Green"])
    XCTAssertTrue(facts.holderWritable && facts.entryWritable)
  }

  /// Facts read again (a tag was changed) still answer for the folder an
  /// alias leads to, not for the alias file.
  func testFactsOfAnAliasKeepAnsweringForItsOriginal() async throws {
    let alias = try FileOperations().createAlias(to: folder, in: place)
    let values = try alias.resourceValues(forKeys: Set(DirectoryLoader.resourceKeys))
    let item = DirectoryLoader.item(alias, values: values)
    let subject = TreeSubject(item: item, entry: PaneModel.enterURL(for: item), role: .item)
    await sidebar.readFacts(of: subject).value
    XCTAssertEqual(sidebar.current(subject).facts?.entryWritable, true)
    await sidebar.refreshFacts(at: [alias])
    XCTAssertEqual(sidebar.current(subject).facts?.entryWritable, true)
  }

  /// Pointing at Desktop must raise no privacy question.
  func testPointingAtAGuardedFolderReadsNothing() async throws {
    let desktop = StandardLocations.home.appendingPathComponent("Desktop", isDirectory: true)
    let subject = row(desktop)
    sidebar.pointerEntered(subject, wasListed: false)
    XCTAssertTrue(sidebar.newestFactsRead.isEmpty)
  }

  // MARK: Rename: one at a time, bookmarks and open branches follow

  func testOneNameIsEditedAtATime() {
    pane.beginRename()
    XCTAssertEqual(pane.renamingID, decoy.path)
    sidebar.beginRename(row(folder), pane: pane)
    XCTAssertNil(pane.renamingID)
    XCTAssertTrue(pane.isEditingField, "file commands wait for the name")
    pane.beginRename()
    XCTAssertNil(sidebar.renaming)
  }

  func testABookmarkFollowsARename() {
    let store = FavoritesStore(paths: [folder.path, place.path, folder.path + "/inner"])
    store.follow(from: folder, to: place.appendingPathComponent("Projects"))
    XCTAssertEqual(
      store.paths,
      [place.path + "/Projects", place.path, place.path + "/Projects/inner"])
  }

  func testARenamedOpenRowStaysOpenWithItsOpenChildren() async throws {
    let inner = try harness.dir("inner", in: folder)
    try harness.dir("deep", in: inner)
    let root = TreeNode(
      url: place, loader: TreeLoader(registry: harness.providers),
      pool: TreeWatcherPool(capacity: 8))
    root.isExpanded = true
    let work = try await unwrapChild("Work", of: root)
    work.isExpanded = true
    let innerNode = try await unwrapChild("inner", of: work)
    innerNode.isExpanded = true
    _ = await innerNode.loadedChildren()

    let renamed = place.appendingPathComponent("Projects")
    root.keepBranchOpen(from: folder.path, to: renamed.path)
    try FileManager.default.moveItem(at: folder, to: renamed)
    root.relist([place.standardizedFileURL.path])
    await expect {
      let now = root.children?.first { $0.name == "Projects" }
      let below = now?.children?.first { $0.name == "inner" }
      return now?.isExpanded == true && below?.isExpanded == true
    }
    XCTAssertNil(root.children?.first { $0.name == "Work" })
    root.isExpanded = false
  }

  private func unwrapChild(_ name: String, of node: TreeNode) async throws -> TreeNode {
    let children = await node.loadedChildren()
    return try XCTUnwrap(children.first { $0.name == name })
  }
}
