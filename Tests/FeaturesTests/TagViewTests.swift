import XCTest

/// Sidebar ▸ Tags: a pane on `tag:///<name>` lists files from anywhere,
/// searches inside that list, cannot go up, and restores to Home.
@MainActor
final class TagViewTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Spotlight does not index the test's sandbox: the tag's files are handed in.
  struct FixedTagProvider: FileSystemProvider {
    let scheme = PlaceURL.scheme
    let items: [FileItem]
    func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] { items }
    func rename(_ url: URL, to name: String) async throws -> URL {
      try await LocalFileSystemProvider().rename(url, to: name)
    }
    func trash(_ urls: [URL]) async throws -> [TrashRecord] {
      try await LocalFileSystemProvider().trash(urls)
    }
    func deletePermanently(_ urls: [URL]) async throws {}
    func createFolder(in dir: URL, name: String) async throws -> URL {
      throw CocoaError(.featureUnsupported)
    }
    func copy(_ sources: [URL], into dir: URL) async throws -> [URL] { [] }
    func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] { [] }
  }

  func testATagListsItsFilesAndBehavesLikeAPlaceNotAFolder() async throws {
    let a = try harness.dir("a")
    let b = try harness.dir("b")
    let report = try harness.file("report.pdf", in: a)
    let notes = try harness.file("notes.txt", in: b)
    let items = try [report, notes].map { url in
      DirectoryLoader.item(
        url, values: try url.resourceValues(forKeys: Set(DirectoryLoader.resourceKeys)))
    }
    let registry = ProviderRegistry([LocalFileSystemProvider(), FixedTagProvider(items: items)])
    let red = try XCTUnwrap(PlaceURL.url(for: .tag("Red")))
    let pane = harness.makePane(at: red, providers: registry)
    defer { pane.retire() }
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 2 }
    XCTAssertTrue(listed)
    XCTAssertTrue(pane.isPlaceView)
    XCTAssertFalse(pane.isRemote)
    XCTAssertFalse(pane.isNetworkVolume, "a tag is not polled")
    XCTAssertEqual(pane.title, "Red")
    XCTAssertFalse(pane.canGoUp)
    XCTAssertFalse(pane.directoryWritable, "nothing can be pasted into a tag")
    XCTAssertEqual(pane.sessionPath, StandardLocations.home.path)
    XCTAssertEqual(
      Set(pane.items.map(\.url)), Set([report, notes].map(\.standardizedFileURL)),
      "real files from different folders")

    pane.searchText = "notes"
    let narrowed = await waitUntil { pane.showsSearchResults && pane.items.count == 1 }
    XCTAssertTrue(narrowed, "search narrows the tag's list")
    XCTAssertEqual(pane.items.first?.name, "notes.txt")
    pane.clearSearch()
  }
}
