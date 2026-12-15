import SwiftUI
import XCTest

/// The core's side of the module seams: a tab holds panes and the
/// core shows one; a session saved with several opens them as tabs without
/// a module; a module's lists survive a build without it; an attachment
/// narrows, badges and leaves with its pane.
@MainActor
final class TabPanesTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func window(at url: URL) -> WindowState {
    WindowState(startURL: url) { [harness] url in harness!.makePane(at: url) }
  }

  func testPanesAreAddedLiveAndRemovedFromTheEndKeepingTheFirst() throws {
    let docs = try harness.dir("docs")
    let window = window(at: harness.root)
    defer { for tab in window.tabs { tab.retire() } }
    let tab = window.activeTab
    let second = tab.appendPane(at: docs)
    XCTAssertEqual(tab.panes.count, 2)
    XCTAssertTrue(second.window === window, "a new pane belongs to the tab's window")
    XCTAssertEqual(second.currentURL, docs.standardizedFileURL)
    tab.activate(second)
    tab.removePanes(from: 1)
    XCTAssertEqual(tab.panes.count, 1)
    XCTAssertTrue(tab.activePane === tab.panes[0], "focus goes back to the first pane")
    XCTAssertFalse(second.isLive, "a removed pane stops its work")
    XCTAssertTrue(tab.detachPanes(from: 0).isEmpty, "the first pane always stays")
  }

  func testWithoutAnArrangementASessionsExtraPanesOpenAsTabsOfTheirOwn() throws {
    let left = try harness.dir("left")
    let right = try harness.dir("right")
    let other = try harness.dir("other")
    let window = window(at: harness.root)
    defer { for tab in window.tabs { tab.retire() } }
    let saved = [
      TabSnapshot(
        panes: [
          PaneSnapshot(path: left.path, viewMode: "list"),
          PaneSnapshot(path: right.path, viewMode: "list"),
        ], layout: "twoVertical", activePaneIndex: 1),
      TabSnapshot(
        panes: [PaneSnapshot(path: other.path, viewMode: "list")], layout: "",
        activePaneIndex: 0),
    ]
    window.replaceTabs(
      with: saved, resolvedPaths: [[left, right], [other]], activeTabIndex: 1)
    XCTAssertEqual(
      window.tabs.map(\.activePane.currentURL),
      [left, right, other].map(\.standardizedFileURL), "nothing of the session is lost")
    XCTAssertTrue(window.tabs.allSatisfy { $0.panes.count == 1 })
    XCTAssertTrue(window.tabs.allSatisfy { $0.arrangementName.isEmpty })
    XCTAssertEqual(window.activeIndex, 2, "the saved active tab stays active")
    XCTAssertTrue(window.tabs.allSatisfy { tab in tab.panes.allSatisfy { $0.window === window } })
  }

  func testAModulesListsAreKeptByABuildWithoutTheModule() async throws {
    let persistence = try harness.makePersistence()
    let entry = BookmarkedPath(path: "/kept/by/a/module", bookmark: Data([1]))
    try persistence.save(AppSaveState(favorites: [], moduleLists: ["some.module": [entry]]))
    let coordinator = SessionCoordinator(persistence: persistence)
    XCTAssertEqual(coordinator.moduleList("some.module"), [entry])
    coordinator.favorites.add(try harness.dir("fav"))  // any change saves the session
    let kept = await waitUntil {
      (try? persistence.load())?.moduleLists["some.module"] == [entry]
        && (try? persistence.load())?.favorites.isEmpty == false
    }
    XCTAssertTrue(kept)
    coordinator.setModuleList([], for: "some.module")
    XCTAssertEqual(try persistence.load()?.moduleLists["some.module"], [])
  }

  func testAnAttachmentNarrowsBadgesShowsABarAndLeavesWithItsPane() async throws {
    try harness.file("keep.txt")
    try harness.file("drop.txt")
    let pane = await harness.pane()
    let attachment = KeepOnly(name: "keep.txt")
    pane.attachment = attachment
    let narrowed = await waitUntil { pane.items.map(\.name) == ["keep.txt"] }
    XCTAssertTrue(narrowed)
    XCTAssertEqual(pane.badge(for: pane.items[0])?.symbol, "star", "its badge comes first")
    try harness.file("new.txt")
    await pane.reloadAndWait()
    XCTAssertGreaterThan(attachment.listings, 0, "it hears about every new listing")
    pane.retire()
    XCTAssertTrue(attachment.retired)
    pane.attachment = nil
  }

  func testFavoritesStopAtTheirLimitAndSayWhy() async throws {
    let favorites = FavoritesStore(paths: (0..<SessionLimits.maxFavorites).map { "/fav\($0)" })
    XCTAssertTrue(favorites.isFull)
    XCTAssertFalse(favorites.add(try harness.dir("extra")))
    XCTAssertTrue(favorites.add(URL(fileURLWithPath: "/fav3")), "already there is not a failure")
    let pane = await harness.pane()
    let window = WindowState(startURL: harness.root) { [pane] _ in pane }
    let sidebar = SidebarModel(registry: harness.providers, favorites: favorites)
    window.sidebar = sidebar
    pane.addSelectionToFavorites()
    XCTAssertEqual(pane.alertMessage, PaneModel.favoritesFullMessage)
    for tab in window.tabs { tab.retire() }
  }

  /// Closing a window keeps its last tab, so nothing else would stop that
  /// tab's panes: the window retires every tab (and its sidebar) itself.
  func testRetiringTheWindowStopsEveryTabsPanes() async throws {
    let window = window(at: harness.root)
    let docs = try harness.dir("docs")
    try harness.file("a.txt", in: docs)
    _ = window.newTab(startingAt: docs)
    window.sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    let panes = window.tabs.flatMap(\.panes)
    XCTAssertEqual(panes.count, 2)
    await panes[1].reloadAndWait()
    panes[1].searchText = "a"
    XCTAssertTrue(panes[1].showsSearchResults)
    window.retire()
    XCTAssertTrue(panes.allSatisfy { !$0.isLive }, "every pane, not just the active tab's")
    XCTAssertFalse(panes[1].showsSearchResults, "a running search is left")
    window.retire()  // closing twice is harmless
  }

  /// Opening many selected folders elsewhere stops at the cap and says so.
  func testOpeningManyFoldersElsewhereIsCappedWithABanner() async throws {
    let window = window(at: harness.root)
    defer { window.retire() }
    for index in 0..<(PaneModel.maxEnclosingFoldersToOpen + 3) { try harness.dir("f\(index)") }
    let pane = window.activePane
    await pane.reloadAndWait()
    pane.selection = Set(pane.items.map(\.id))
    XCTAssertEqual(pane.foldersToOpenElsewhere().count, PaneModel.maxEnclosingFoldersToOpen)
    XCTAssertEqual(
      window.notices.shownText(.info),
      "Opened \(PaneModel.maxEnclosingFoldersToOpen) of \(PaneModel.maxEnclosingFoldersToOpen + 3) folders."
    )
  }

  /// What a filter hides is not selected after a reload.
  func testTheSelectionKeepsOnlyWhatIsShown() async throws {
    try harness.file("keep.txt")
    let drop = try harness.file("drop.txt")
    let pane = await harness.pane()
    pane.selection = Set(pane.items.map(\.id))
    pane.attachment = KeepOnly(name: "keep.txt")
    await pane.reloadAndWait()
    XCTAssertFalse(pane.selection.contains(drop.path), "\(pane.selection)")
    pane.attachment = nil
  }

  /// A retired pane starts no listing and no plugin calls for late tasks.
  func testARetiredPaneStartsNothingNew() async throws {
    let pane = await harness.pane()
    pane.retire()
    let generation = pane.loadGeneration
    pane.load()
    XCTAssertEqual(pane.loadGeneration, generation)
    pane.refreshPluginColumns()
    XCTAssertTrue(pane.columnTasks.isEmpty)
  }

  /// Every window's tree shares one watcher pool: the descriptor cap is the app's.
  func testSidebarsShareOneWatcherPool() {
    let first = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    let second = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    XCTAssertTrue(first.watcherPool === second.watcherPool)
    first.retire()
    second.retire()
  }

  func testTheSidebarSaysWhenFavoritesAreFull() async throws {
    let favorites = FavoritesStore(paths: (0..<SessionLimits.maxFavorites).map { "/fav\($0)" })
    let sidebar = SidebarModel(registry: harness.providers, favorites: favorites)
    defer { sidebar.retire() }
    let pane = await harness.pane()
    XCTAssertFalse(sidebar.addFavorite(try harness.dir("extra"), reportingTo: pane))
    XCTAssertEqual(pane.alertMessage, PaneModel.favoritesFullMessage)
  }

  /// A reveal cancelled by a newer navigation expands nothing more.
  func testACancelledRevealExpandsNothing() async throws {
    let deep = try harness.dir("one/two", in: harness.root)
    let node = TreeNode(
      url: harness.root, name: "root", loader: TreeLoader(registry: harness.providers),
      pool: TreeWatcherPool(capacity: 4))
    let task = Task { () -> TreeNode? in
      withUnsafeCurrentTask { $0?.cancel() }
      return await node.reveal(deep)
    }
    let found = await task.value
    XCTAssertNil(found)
    XCTAssertFalse(node.isExpanded)
  }
}

/// A test attachment: shows one name only and badges it.
@MainActor
private final class KeepOnly: PaneAttachment {
  let name: String
  var listings = 0
  var retired = false
  init(name: String) { self.name = name }

  func visibleItems(_ sorted: [FileItem], in pane: PaneModel) -> [FileItem] {
    sorted.filter { $0.name == name }
  }
  func badge(for item: FileItem, in pane: PaneModel) -> (symbol: String, color: String)? {
    ("star", "accent")
  }
  func bar(for pane: PaneModel) -> AnyView { AnyView(EmptyView()) }
  func listingChanged(in pane: PaneModel) { listings += 1 }
  func paneRetired(_ pane: PaneModel) { retired = true }
}
