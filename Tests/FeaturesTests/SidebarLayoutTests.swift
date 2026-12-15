import XCTest

/// Favorites are bookmarks; the tree's roots have the user's
/// order and visibility.
@MainActor
final class SidebarLayoutTests: XCTestCase {
  var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SidebarLayout-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: root) }

  // MARK: Favorites as bookmarks

  func testSeedsAreOrdinaryBookmarksAndComeBackOnRequest() throws {
    let store = FavoritesStore()
    let seeds = FavoritesStore.defaultURLs.map(\.path)
    XCTAssertEqual(store.paths, seeds, "Desktop, Documents, Downloads at first")
    var saved: [String]?
    store.onChange = { saved = $0 }
    let work = root.appendingPathComponent("Work", isDirectory: true)
    store.add(work)
    let documents = try XCTUnwrap(seeds.dropFirst().first)
    store.remove(documents)
    XCTAssertFalse(store.paths.contains(documents), "a seed can be removed like any bookmark")
    XCTAssertTrue(store.lacksDefaults)
    store.restoreDefaults()
    XCTAssertEqual(
      Array(store.paths.prefix(1)), [documents], "the missing seed comes back at the top")
    XCTAssertEqual(
      store.paths.filter { $0 == work.standardizedFileURL.path }.count, 1, "own bookmarks stay")
    XCTAssertFalse(store.lacksDefaults)
    store.restoreDefaults()
    XCTAssertEqual(Set(store.paths).count, store.paths.count, "never twice")
    store.move(fromOffsets: IndexSet(integer: store.paths.count - 1), toOffset: 0)
    XCTAssertEqual(store.paths.first, work.standardizedFileURL.path)
    XCTAssertEqual(saved, store.paths, "every change is handed over to be saved, in order")
    store.toggle(work)
    XCTAssertFalse(store.isFavorite(work))
  }

  func testAnEmptyListStaysEmpty() {
    let store = FavoritesStore(paths: [])
    XCTAssertTrue(store.favorites.isEmpty, "the user removed everything: no seeds forced back")
    XCTAssertTrue(store.lacksDefaults)
  }

  // MARK: Order and visibility

  func testOrderKeepsTheUsersChoiceAndPlacesNewItemsWhereTheDefaultHasThem() {
    XCTAssertEqual(SidebarLayout.order(from: ""), SidebarItem.defaultOrder)
    let custom = SidebarLayout.order(from: "bin,home,favorites,unknown,home")
    XCTAssertEqual(
      custom.filter { [.bin, .home, .favorites].contains($0) }, [.bin, .home, .favorites],
      "the user's order; unknown and repeated names dropped")
    XCTAssertEqual(
      Set(custom), Set(SidebarItem.allCases), "items the setting does not name are added")
    let disk = custom.firstIndex(of: .disk)
    let home = custom.firstIndex(of: .home)
    XCTAssertEqual(
      disk, home.map { $0 + 1 }, "an added item goes after the item the default puts before it")
    XCTAssertEqual(
      SidebarLayout.order(from: SidebarLayout.orderSetting(custom)), custom, "round trip")
  }

  func testVisibilityDefaultsAndRoundTrip() {
    XCTAssertEqual(SidebarLayout.hidden(from: nil), [.applications], "Applications starts hidden")
    XCTAssertEqual(SidebarLayout.hidden(from: ""), [], "an empty setting hides nothing")
    let visible = SidebarLayout.visible(order: "", hidden: "applications,bin")
    XCTAssertEqual(visible.first, .favorites)
    XCTAssertFalse(visible.contains(.bin))
    XCTAssertFalse(visible.contains(.applications))
    XCTAssertEqual(
      Array(visible.prefix(3)), [.favorites, .home, .disk], "Home first, then the startup disk")
    XCTAssertEqual(SidebarLayout.hiddenSetting([.bin, .applications]), "applications,bin")
  }

  // MARK: First launch

  func testPlacesIncludeAirDrop() throws {
    let url = try XCTUnwrap(PlaceURL.url(for: .airDrop))
    XCTAssertEqual(PlaceURL.place(of: url), .airDrop)
    XCTAssertEqual(Place.airDrop.title, String(localized: "AirDrop"))
  }
}

/// One tree per path: the deepest root shows a folder.
final class SidebarRevealRuleTests: XCTestCase {
  func testTheDeepestRootWins() {
    let disk = URL(fileURLWithPath: "/")
    let home = URL(fileURLWithPath: "/Users/me")
    let cloud = URL(fileURLWithPath: "/Users/me/Library/CloudStorage/SomeCloud")
    let usb = URL(fileURLWithPath: "/Volumes/USB")
    let roots = [disk, home, cloud, usb]
    XCTAssertEqual(
      SidebarModel.deepestRoot(
        containing: URL(fileURLWithPath: "/Users/me/Documents/x"), among: roots), home)
    XCTAssertEqual(
      SidebarModel.deepestRoot(
        containing: URL(fileURLWithPath: "/Users/me/Library/CloudStorage/SomeCloud/a"), among: roots
      ),
      cloud)
    XCTAssertEqual(
      SidebarModel.deepestRoot(containing: URL(fileURLWithPath: "/Library/Fonts"), among: roots),
      disk)
    XCTAssertEqual(
      SidebarModel.deepestRoot(
        containing: URL(fileURLWithPath: "/Volumes/USB/Photos"), among: roots), usb)
    XCTAssertEqual(
      SidebarModel.deepestRoot(
        containing: URL(fileURLWithPath: "/Users/meme"), among: [home, disk]), disk,
      "a sibling with a longer name is not inside Home")
  }
}

/// Choosing a sidebar row: a group's implicit identifier is never a path.
@MainActor
final class SidebarChoiceTests: XCTestCase {
  func testGroupsFoldAndOnlyAbsolutePathsOpen() throws {
    let servers = RemoteServers(databaseURL: nil, credentials: InMemoryCredentialStore())
    XCTAssertEqual(
      SidebarView.choice(for: "favorites", servers: servers), .group(.favorites),
      "a click on Favorites folds it")
    XCTAssertEqual(SidebarView.choice(for: "network", servers: servers), .group(.network))
    XCTAssertEqual(SidebarView.choice(for: "tags", servers: servers), .group(.tags))
    XCTAssertEqual(
      SidebarView.choice(for: "home", servers: servers), .none,
      "a bare word is never opened as a relative path")
    XCTAssertEqual(SidebarView.choice(for: "/Users", servers: servers), .folder("/Users"))
    XCTAssertEqual(
      SidebarView.choice(for: SidebarView.connectSelectionID, servers: servers), .connect)
    XCTAssertEqual(
      SidebarView.choice(for: SidebarView.nearbySelectionPrefix + "smb://nas", servers: servers),
      .nearby("smb://nas"))
    let recents = try XCTUnwrap(PlaceURL.url(for: .recents))
    XCTAssertEqual(
      SidebarView.choice(for: recents.absoluteString, servers: servers), .place(recents))
  }

  /// Downloads is a favorite and a node of the Home tree. Clicking the tree
  /// node navigates there; the selection must stay on the row that was clicked.
  func testEitherRowOfAFolderKeepsTheSelectionWhenThePaneArrivesThere() {
    let servers = RemoteServers(databaseURL: nil, credentials: InMemoryCredentialStore())
    let downloads = URL(fileURLWithPath: "/Users/someone/Downloads", isDirectory: true)
    let treeTag = SidebarView.selectionID(for: downloads, servers: servers)
    let favoriteTag = SidebarView.selectionID(for: downloads, servers: servers, bookmarked: true)
    XCTAssertTrue(SidebarView.rowShows(downloads, selection: treeTag, servers: servers))
    XCTAssertTrue(SidebarView.rowShows(downloads, selection: favoriteTag, servers: servers))
    let documents = URL(fileURLWithPath: "/Users/someone/Documents", isDirectory: true)
    XCTAssertFalse(SidebarView.rowShows(documents, selection: treeTag, servers: servers))
    XCTAssertFalse(SidebarView.rowShows(downloads, selection: nil, servers: servers))
    XCTAssertFalse(SidebarView.rowShows(downloads, selection: "favorites", servers: servers))
  }

  /// A favorite (or Applications) and the tree can show one folder: each row
  /// keeps its own tag, since a List's selection tag must name a single row.
  func testABookmarkedFolderHasItsOwnTagApartFromTheTree() {
    let servers = RemoteServers(databaseURL: nil, credentials: InMemoryCredentialStore())
    let documents = URL(fileURLWithPath: "/Users/someone/Documents", isDirectory: true)
    let favoriteTag = SidebarView.selectionID(for: documents, servers: servers, bookmarked: true)
    let treeTag = SidebarView.selectionID(for: documents, servers: servers)
    XCTAssertNotEqual(favoriteTag, treeTag)
    XCTAssertEqual(treeTag, documents.path, "the tree's node keeps the plain path")
    XCTAssertEqual(
      SidebarView.choice(for: favoriteTag, servers: servers), .folder(documents.path),
      "choosing the favorite opens the folder")
  }
}
