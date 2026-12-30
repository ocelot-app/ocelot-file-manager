import XCTest

/// The list follows the disk: while changes stream in, while a place is still
/// being read, in search results and in the sidebar tree.
@MainActor
final class FreshListingTests: XCTestCase {
  private var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func isShown(_ name: String, in pane: PaneModel) -> Bool {
    pane.items.contains { $0.name == name }
  }

  // MARK: Pacing

  /// Changes closer together than one listing takes: each used to throw away
  /// the listing that ran, so nothing was shown until they stopped.
  func testAStreamOfChangesDoesNotHoldTheListBack() async throws {
    let provider = PacedProvider(delay: .milliseconds(400))
    let pane = harness.makePane(at: harness.root, providers: ProviderRegistry([provider]))
    let ready = await waitUntil { !pane.isLoading }
    XCTAssertTrue(ready)
    var updates = 0
    var shown = pane.items.count
    let end = ContinuousClock.now + .seconds(6)
    var made = 0
    while ContinuousClock.now < end {
      try harness.file("new\(made)")
      made += 1
      try await Task.sleep(for: .milliseconds(100))
      if pane.items.count != shown {
        shown = pane.items.count
        updates += 1
      }
    }
    XCTAssertGreaterThanOrEqual(updates, 2, "\(made) files made in one stream")
    let complete = await waitUntil { pane.items.count == made }
    XCTAssertTrue(complete, "the last change is listed too")
    pane.retire()
  }

  func testAChangeDuringAListingAsksForOneMore() async {
    let pacer = ReloadPacer(debounce: .milliseconds(10), maxLatency: .milliseconds(50))
    var reloads = 0
    pacer.listingBegan()
    for _ in 0..<5 { pacer.changed { reloads += 1 } }
    try? await Task.sleep(for: .milliseconds(100))  // proves that nothing starts meanwhile
    XCTAssertEqual(reloads, 0)
    pacer.listingEnded()
    let reloaded = await waitUntil { reloads > 0 }
    XCTAssertTrue(reloaded)
    try? await Task.sleep(for: .milliseconds(100))  // proves that it was one
    XCTAssertEqual(reloads, 1)
  }

  /// A folder that takes long to read and never stops changing leaves the
  /// processor free for as long as it kept it busy.
  func testALongListingIsFollowedByARestAsLong() async {
    let pacer = ReloadPacer(debounce: .milliseconds(10), maxLatency: .milliseconds(50))
    pacer.listingBegan()
    try? await Task.sleep(for: .milliseconds(400))
    pacer.listingEnded()
    let ended = ContinuousClock.now
    var reloaded: ContinuousClock.Instant?
    pacer.changed { reloaded = .now }
    let done = await waitUntil { reloaded != nil }
    XCTAssertTrue(done)
    XCTAssertGreaterThanOrEqual(ended.duration(to: reloaded ?? ended), .milliseconds(390))
  }

  func testALeftFolderAsksForNothing() async {
    let pacer = ReloadPacer(debounce: .milliseconds(10), maxLatency: .milliseconds(50))
    var reloads = 0
    pacer.changed { reloads += 1 }
    pacer.forgetChanges()
    try? await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(reloads, 0)
  }

  // MARK: A place still being read

  /// A change made while the folder is read for the first time.
  func testTheWatchStartsBeforeTheListing() async throws {
    let provider = PacedProvider(delay: .milliseconds(300))
    let pane = harness.makePane(at: harness.root, providers: ProviderRegistry([provider]))
    let listed = await waitUntil { provider.finished == 1 }  // read, and not yet handed over
    XCTAssertTrue(listed)
    try harness.file("late.txt")
    let shown = await waitUntil { self.isShown("late.txt", in: pane) }
    XCTAssertTrue(shown)
    pane.retire()
  }

  /// The rows of the previous folder must not stand under the new one's name.
  func testTheOldRowsGoWhileANewPlaceIsRead() async throws {
    let slow = try harness.dir("slow")
    try harness.file("inside.txt", in: slow)
    try harness.file("old.txt")
    let provider = PacedProvider(delay: .milliseconds(1500), only: slow)
    let pane = harness.makePane(at: harness.root, providers: ProviderRegistry([provider]))
    let ready = await waitUntil { self.isShown("old.txt", in: pane) }
    XCTAssertTrue(ready)
    pane.navigate(to: slow)
    let cleared = await waitUntil { pane.items.isEmpty }
    XCTAssertTrue(cleared)
    XCTAssertTrue(pane.isLoading, "cleared while the new folder is still read")
    XCTAssertFalse(pane.directoryWritable)
    let shown = await waitUntil { self.isShown("inside.txt", in: pane) }
    XCTAssertTrue(shown)
    pane.retire()
  }

  /// "245 GB available" of the last disk does not stand under an error.
  func testAFailedListingKeepsNoFreeSpace() async throws {
    let locked = try harness.dir("locked")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    }
    let pane = await harness.pane()
    pane.isVolumeRoot = true
    pane.freeSpace = 245
    pane.totalSpace = 500
    pane.navigate(to: locked)
    let failed = await waitUntil { pane.loadError != nil }
    XCTAssertTrue(failed)
    XCTAssertFalse(pane.isVolumeRoot)
    XCTAssertNil(pane.freeSpace)
    XCTAssertNil(pane.totalSpace)
  }

  // MARK: Search results

  private func searching(_ text: String, expecting count: Int) async -> PaneModel {
    let pane = await harness.pane()
    pane.searchText = text
    // The plain listing stays until the search begins: only results count.
    let found = await waitUntil { pane.searchResults.count == count && !pane.isSearchRunning }
    XCTAssertTrue(found, "\(pane.items.map(\.name))")
    return pane
  }

  func testAResultDeletedByAnotherProgramLeaves() async throws {
    let folder = try harness.dir("deep")
    let gone = try harness.file("needle-a.txt", in: folder)
    try harness.file("needle-b.txt", in: folder)
    let pane = await searching("needle", expecting: 2)
    let registry = PaneRegistry()
    registry.register(pane)
    pane.selectAll()
    try FileManager.default.removeItem(at: gone)
    registry.fileSystemChanged([
      FileSystemEvents.Event(
        path: folder.path + "/", id: 1, subtreeChanged: false, historyDone: false,
        idsWrapped: false)
    ])
    let left = await waitUntil { pane.items.map(\.name) == ["needle-b.txt"] }
    XCTAssertTrue(left, "\(pane.items.map(\.name))")
    XCTAssertEqual(pane.selection.count, 1, "what is gone is not selected")
    pane.clearSearch()
  }

  func testARenamedResultShowsItsNewName() async throws {
    let folder = try harness.dir("deep")
    let old = try harness.file("needle-a.txt", in: folder)
    let pane = await searching("needle", expecting: 1)
    pane.renamingID = pane.items.first?.id
    pane.commitRename("needle-z.txt")
    let renamed = await waitUntil { pane.items.map(\.name) == ["needle-z.txt"] }
    XCTAssertTrue(renamed, "\(pane.items.map(\.name))")
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    pane.clearSearch()
  }

  /// Gone from the results when trashed, back in them when that is undone.
  func testATrashedResultLeavesAndUndoBringsItBack() async throws {
    let folder = try harness.dir("deep")
    try harness.file("needle-a.txt", in: folder)
    let pane = await searching("needle", expecting: 1)
    let registry = PaneRegistry()
    registry.register(pane)
    harness.undo.onDidApply = { registry.reloadLivePanes(showing: $0) }
    pane.selectAll()
    pane.trashSelection()
    let left = await waitUntil { pane.items.isEmpty }
    XCTAssertTrue(left)
    let canUndo = await waitUntil { self.harness.undo.canUndo && !pane.isMutating }
    XCTAssertTrue(canUndo)
    await harness.undo.undo()
    let back = await waitUntil { pane.items.map(\.name) == ["needle-a.txt"] }
    XCTAssertTrue(back, "\(pane.items.map(\.name))")
    pane.clearSearch()
  }

  // MARK: Sidebar tree

  private func node(_ url: URL, _ pool: TreeWatcherPool) -> TreeNode {
    TreeNode(
      url: url, loader: TreeLoader(registry: harness.providers, showsArchives: { false }),
      pool: pool)
  }

  private func names(_ node: TreeNode) -> [String] { (node.children ?? []).map(\.name) }

  func testAFolderOpenedAgainShowsWhatIsThereNow() async throws {
    let top = try harness.dir("top")
    try harness.dir("a", in: top)
    let node = node(top, TreeWatcherPool())
    node.isExpanded = true
    let listed = await waitUntil { self.names(node) == ["a"] }
    XCTAssertTrue(listed)
    node.isExpanded = false
    let made = try harness.dir("b", in: top)
    let found = await node.reveal(made)
    XCTAssertEqual(found?.name, "b", "a folder made while the branch was closed")
    XCTAssertEqual(names(node), ["a", "b"])
    node.isExpanded = false
  }

  func testAFolderMadeAnewUnderTheSameNameIsFollowed() async throws {
    let top = try harness.dir("top")
    let sub = try harness.dir("sub", in: top)
    try harness.dir("a", in: sub)
    let pool = TreeWatcherPool()
    let node = node(top, pool)
    node.isExpanded = true
    let watched = await waitUntil { self.names(node) == ["sub"] && pool.isWatching(top) }
    XCTAssertTrue(watched)
    let child = try XCTUnwrap(node.children?.first)
    child.isExpanded = true
    let open = await waitUntil { self.names(child) == ["a"] && pool.isWatching(sub) }
    XCTAssertTrue(open)
    try FileManager.default.removeItem(at: sub)
    try harness.dir("new", in: harness.dir("sub", in: top))
    let relisted = await waitUntil {
      self.names(node.children?.first ?? node) == ["new"]
    }
    XCTAssertTrue(relisted, "\(names(node.children?.first ?? node))")
    node.setExpanded(false)
  }

  /// The pool holds a limited number of watches; a node that lost its own
  /// still follows what the system reports.
  func testAnOpenFolderWithoutAWatchFollowsTheSystemsReport() async throws {
    let top = try harness.dir("top")
    let pool = TreeWatcherPool()
    let node = node(top, pool)
    node.isExpanded = true
    let watched = await waitUntil { node.children != nil && pool.isWatching(top) }
    XCTAssertTrue(watched)
    pool.releaseAll()
    try harness.dir("made", in: top)
    node.changedElsewhere([top.standardizedFileURL.path])
    let shown = await waitUntil { self.names(node) == ["made"] }
    XCTAssertTrue(shown)
    node.isExpanded = false
  }
}

/// The local file system, slowed down: `finished` counts the listings that
/// are read, `delay` passes before each is handed over.
private final class PacedProvider: FileSystemProvider, @unchecked Sendable {
  let scheme = "file"
  private let local = LocalFileSystemProvider()
  private let delay: Duration
  private let only: URL?
  private let lock = NSLock()
  // Guarded by `lock`.
  private var count = 0
  var finished: Int { lock.withLock { count } }

  init(delay: Duration, only: URL? = nil) {
    self.delay = delay
    self.only = only
  }

  func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] {
    let items = try await local.list(directory, includeHidden: includeHidden)
    lock.withLock { count += 1 }
    if only == nil || only?.path == directory.path { try await Task.sleep(for: delay) }
    return items
  }
  func rename(_ url: URL, to name: String) async throws -> URL {
    try await local.rename(url, to: name)
  }
  func trash(_ urls: [URL]) async throws -> [TrashRecord] { try await local.trash(urls) }
  func deletePermanently(_ urls: [URL]) async throws { try await local.deletePermanently(urls) }
  func createFolder(in dir: URL, name: String) async throws -> URL {
    try await local.createFolder(in: dir, name: name)
  }
  func copy(_ sources: [URL], into dir: URL) async throws -> [URL] {
    try await local.copy(sources, into: dir)
  }
  func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] {
    try await local.move(sources, into: dir)
  }
}
