import XCTest

/// A listing that names an item twice (a server, an archive or a plugin
/// repeating an entry) must neither trap the pane's row index nor give the
/// sidebar's tree two rows with one id.
@MainActor
final class ListingIdentityTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func repeatedItems() throws -> [FileItem] {
    let folder = try harness.dir("photos")
    let file = try harness.file("a.txt")
    let keys = Set(DirectoryLoader.resourceKeys)
    let items = try [folder, file].map { url in
      DirectoryLoader.item(url, values: try url.resourceValues(forKeys: keys))
    }
    return items + items.reversed()
  }

  func testAPaneShowsARepeatedItemOnce() async throws {
    let items = try repeatedItems()
    let provider = TagViewTests.FixedTagProvider(items: items)
    let registry = ProviderRegistry([LocalFileSystemProvider(), provider])
    let red = try XCTUnwrap(PlaceURL.url(for: .tag("Red")))
    let pane = harness.makePane(at: red, providers: registry)
    defer { pane.retire() }
    let listed = await waitUntil { !pane.isLoading && !pane.items.isEmpty }
    XCTAssertTrue(listed)
    XCTAssertEqual(pane.items.map(\.name).sorted(), ["a.txt", "photos"])
    pane.selection = [items[0].id]
    XCTAssertEqual(pane.selectedItems.map(\.name), ["photos"])
  }

  func testTheTreeListsARepeatedFolderOnce() async throws {
    let provider = TagViewTests.FixedTagProvider(items: try repeatedItems())
    let loader = TreeLoader(registry: ProviderRegistry([provider]), showsArchives: { false })
    let red = try XCTUnwrap(PlaceURL.url(for: .tag("Red")))
    let folders = try await loader.subdirectories(of: red)
    XCTAssertEqual(folders.map(\.name), ["photos"])
  }

  func testUniquedByIDKeepsTheFirstInOrder() throws {
    let items = try repeatedItems()
    XCTAssertEqual(items.uniquedByID().map(\.name), ["photos", "a.txt"])
    XCTAssertEqual([FileItem]().uniquedByID(), [])
  }

  /// A server may hold "Café" twice, composed and decomposed: one id, so one
  /// row — and the window says so once, so the hidden item is not a mystery.
  func testSameLookingNamesOnAServerAreReportedOnce() async throws {
    let folder = try XCTUnwrap(URL(string: "place:///tag/Red/"))
    let items = ["Café", "Cafe\u{301}", "Café", "notes"].map { name in
      FileItem(url: folder.appendingPathComponent(name), name: name, isDirectory: false)
    }
    let registry = ProviderRegistry(
      [LocalFileSystemProvider(), TagViewTests.FixedTagProvider(items: items)])
    let window = WindowState(startURL: harness.root) { [harness] url in
      harness!.makePane(at: url, providers: registry)
    }
    defer { window.retire() }
    let pane = window.activePane
    pane.navigate(to: try XCTUnwrap(PlaceURL.url(for: .tag("Red"))))
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 2 }
    XCTAssertTrue(listed, "\(pane.items.map(\.name))")
    let banner = try XCTUnwrap(window.notices.shownText(.warning))
    XCTAssertTrue(banner.contains("2 more items"), banner)
    window.dismissNotice(.warning)
    await pane.reloadAndWait()
    XCTAssertTrue(window.notices.isEmpty, "said once per folder, not on every reload")
  }
}
