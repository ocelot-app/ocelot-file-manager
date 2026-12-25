import XCTest

/// A column's `refreshWhenChanged` file is watched through its folder; a
/// change reports the column stale, the plugin is never involved.
@MainActor
final class ColumnRefreshWatchersTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private func repository(_ name: String = "repo") throws -> (root: URL, git: URL) {
    let root = sandbox.root.appendingPathComponent(name, isDirectory: true)
    let git = root.appendingPathComponent(".git", isDirectory: true)
    try FileManager.default.createDirectory(
      at: git.appendingPathComponent("refs"), withIntermediateDirectories: true)
    try "v1".write(to: git.appendingPathComponent("index"), atomically: true, encoding: .utf8)
    return (root, git)
  }

  func testAReplacedFileReportsItsColumnsOnceAfterTheDebounce() async throws {
    let repo = try repository()
    let watchers = ColumnRefreshWatchers()
    var reports: [Set<ColumnID>] = []
    watchers.onStale = { reports.append($0) }
    let column = ColumnID("p/c")
    watchers.watch(column, triggers: [".git/index"], from: repo.root.path)
    let watching = await waitUntil { watchers.watchedFolders.count == 1 }
    XCTAssertTrue(watching)
    // A writer that replaces the file by renaming a new one over it, twice in a burst.
    for version in ["v2", "v3"] {
      try version.write(
        to: repo.git.appendingPathComponent("index.lock"), atomically: false, encoding: .utf8)
      _ = try FileManager.default.replaceItemAt(
        repo.git.appendingPathComponent("index"),
        withItemAt: repo.git.appendingPathComponent("index.lock"))
    }
    let reported = await waitUntil { !reports.isEmpty }
    XCTAssertTrue(reported)
    try await Task.sleep(for: DirectoryWatcher.debounce * 3)
    XCTAssertEqual(reports, [[column]], "a burst is one report")
    try "v4".write(
      to: repo.git.appendingPathComponent("index.lock"), atomically: false, encoding: .utf8)
    _ = try FileManager.default.replaceItemAt(
      repo.git.appendingPathComponent("index"),
      withItemAt: repo.git.appendingPathComponent("index.lock"))
    let again = await waitUntil { reports.count == 2 }
    XCTAssertTrue(again, "the folder watcher survives the replacement")
  }

  func testColumnsShareAFolderAndForgettingStopsTheWatch() async throws {
    let repo = try repository()
    let sub = repo.root.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let watchers = ColumnRefreshWatchers()
    watchers.watch(ColumnID("a/c"), triggers: [".git/index"], from: repo.root.path)
    watchers.watch(ColumnID("b/c"), triggers: [".git/index"], from: sub.path)
    let both = await waitUntil { watchers.watchedColumns == [ColumnID("a/c"), ColumnID("b/c")] }
    XCTAssertTrue(both, "\(watchers.watchedColumns)")
    XCTAssertEqual(watchers.watchedFolders.count, 1, "one watcher for both columns")
    watchers.forget([ColumnID("a/c")])
    XCTAssertEqual(watchers.watchedFolders.count, 1, "still watched for the other column")
    watchers.forget([ColumnID("b/c")])
    XCTAssertTrue(watchers.watchedFolders.isEmpty)
  }

  func testALookupThatEndsAfterTheColumnWasForgottenStartsNoWatch() async throws {
    let repo = try repository()
    let watchers = ColumnRefreshWatchers()
    watchers.watch(ColumnID("a/c"), triggers: [".git/index"], from: repo.root.path)
    watchers.forget([ColumnID("a/c")])  // the plugin is disabled before the lookup lands
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(
      watchers.watchedFolders.isEmpty, "a late lookup does not watch for a disabled plugin")
  }

  func testTheWatchedFoldersAreBoundedAndNetworkVolumesSkipped() async throws {
    let watchers = ColumnRefreshWatchers()
    for index in 0..<(ColumnRefreshWatchers.capacity + 4) {
      let folder = sandbox.root.appendingPathComponent("r\(index)/.git", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try "x".write(to: folder.appendingPathComponent("index"), atomically: true, encoding: .utf8)
      watchers.watch(
        ColumnID("p/c"), triggers: [".git/index"], from: folder.deletingLastPathComponent().path)
    }
    let filled = await waitUntil { watchers.watchedFolders.count == ColumnRefreshWatchers.capacity }
    XCTAssertTrue(filled, "\(watchers.watchedFolders.count)")
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(
      watchers.watchedFolders.count, ColumnRefreshWatchers.capacity,
      "never more descriptors than the cap")

    let remote = ColumnRefreshWatchers()
    let repo = try repository()
    remote.mounts = networkVolume(at: repo.root)
    remote.watch(ColumnID("p/c"), triggers: [".git/index"], from: repo.root.path)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertTrue(
      remote.watchedFolders.isEmpty, "nothing is looked up or watched on a network volume")
    watchers.stopAll()
    XCTAssertTrue(watchers.watchedFolders.isEmpty)
  }

  // MARK: Folders reached through a symbolic link

  func testALinkIntoARepositoryWatchesThatRepository() async throws {
    let repo = try repository()
    let deep = repo.root.appendingPathComponent("sub/deep", isDirectory: true)
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: deep)
    let watchers = ColumnRefreshWatchers()
    var reports: [Set<ColumnID>] = []
    watchers.onStale = { reports.append($0) }
    let column = ColumnID("p/c")
    watchers.watch(column, triggers: [".git/index"], from: link.path)
    let watching = await waitUntil { watchers.watchedFolders == [repo.git.path] }
    XCTAssertTrue(watching, "\(watchers.watchedFolders)")
    try "v2".write(to: repo.git.appendingPathComponent("index"), atomically: true, encoding: .utf8)
    let reported = await waitUntil { reports == [[column]] }
    XCTAssertTrue(reported, "a change of the index reaches the column")
    watchers.stopAll()
  }

  /// git looks from the folder's real place, so the repository the link
  /// itself lies in is the wrong one.
  func testALinkFromOneRepositoryIntoAnotherWatchesTheOther() async throws {
    let outer = try repository("outer")
    let other = try repository("other")
    let sub = other.root.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let link = outer.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sub)
    let watchers = ColumnRefreshWatchers()
    watchers.watch(ColumnID("p/c"), triggers: [".git/index"], from: link.path)
    let watching = await waitUntil { !watchers.watchedFolders.isEmpty }
    XCTAssertTrue(watching)
    XCTAssertEqual(watchers.watchedFolders, [other.git.path])
    watchers.stopAll()
  }

  /// Both links lie in a repository, so a search from the link would find one.
  func testALinkToANetworkVolumeOrToNothingWatchesNothing() async throws {
    let outer = try repository("outer")
    let share = try repository("share")
    let toShare = outer.root.appendingPathComponent("toShare")
    try FileManager.default.createSymbolicLink(at: toShare, withDestinationURL: share.root)
    let broken = outer.root.appendingPathComponent("broken")
    try FileManager.default.createSymbolicLink(
      at: broken, withDestinationURL: sandbox.root.appendingPathComponent("gone"))
    let watchers = ColumnRefreshWatchers()
    watchers.mounts = networkVolume(at: share.root)
    watchers.watch(ColumnID("share/c"), triggers: [".git/index"], from: toShare.path)
    watchers.watch(ColumnID("broken/c"), triggers: [".git/index"], from: broken.path)
    // The local repository is watched last: once it is, the lookups work.
    watchers.watch(ColumnID("local/c"), triggers: [".git/index"], from: outer.root.path)
    let watching = await waitUntil { watchers.watchedColumns.contains(ColumnID("local/c")) }
    XCTAssertTrue(watching)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(watchers.watchedFolders, [outer.git.path])
    XCTAssertEqual(watchers.watchedColumns, [ColumnID("local/c")])
    watchers.stopAll()
  }

  /// A mount table with `folder` as its one network volume, under both spellings of its path.
  private func networkVolume(at folder: URL) -> @Sendable () -> MountTable {
    let table = MountTable(networkMountPoints: [
      folder.path,
      PathResolver.resolve(folder.path, mounts: MountTable(networkMountPoints: [])).path,
    ])
    return { table }
  }

  func testTheCatalogDropsTheColumnWhenTheIndexChanges() async throws {
    let repo = try repository()
    let manifest = manifestJSON(id: "dev.test.git", permissions: [])
      .replacingOccurrences(
        of: #""entry": "main.js""#,
        with:
          #""columns": [{"id": "c", "title": "C", "refreshWhenChanged": [".git/index"]}], "entry": "main.js""#
      )
    try sandbox.install(
      "git", manifest: manifest,
      script: """
        var calls = 0;
        ocelot.provideColumn("c", function (paths) { calls += 1; var o = {}; paths.forEach(function (p) { o[p] = "v" + calls; }); return o; });
        """)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    catalog.setEnabled("dev.test.git", true)
    XCTAssertEqual(catalog.plugins.first?.status, .ok, "\(catalog.plugins.first?.status as Any)")
    var told = 0
    catalog.onColumnValuesChanged = { told += 1 }
    let column = try XCTUnwrap(catalog.activeColumns.first)
    let items = [
      PluginCatalog.ColumnItem(path: repo.root.appendingPathComponent("a.txt").path, mtime: nil)
    ]
    let ctx = CommandContext(selectionPaths: [], directoryPath: repo.root.path, paneID: "p")
    let first = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(first.values.first, .text("v1"))
    let watching = await waitUntil { catalog.refreshWatchers.watchedFolders.count == 1 }
    XCTAssertTrue(watching)
    try "staged".write(
      to: repo.git.appendingPathComponent("index"), atomically: true, encoding: .utf8)
    let refreshed = await waitUntil { told == 1 }
    XCTAssertTrue(refreshed, "the panes are told without the plugin being asked")
    let second = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(second.values.first, .text("v2"), "the cached value was dropped")
    catalog.setEnabled("dev.test.git", false)
    XCTAssertTrue(
      catalog.refreshWatchers.watchedFolders.isEmpty, "disabling the plugin stops its watch")
  }

  /// An evicted folder's resolutions go with it: listing that folder again
  /// watches it again instead of silently stopping its refreshes.
  func testAnEvictedFolderIsWatchedAgainWhenListedAgain() async throws {
    let watchers = ColumnRefreshWatchers()
    watchers.mounts = { MountTable(networkMountPoints: []) }
    let column = ColumnID("p/c")
    var roots: [URL] = []
    for index in 0...ColumnRefreshWatchers.capacity {
      let root = sandbox.root.appendingPathComponent("r\(index)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
      try "x".write(
        to: root.appendingPathComponent(".git/index"), atomically: true, encoding: .utf8)
      roots.append(root)
      watchers.watch(column, triggers: [".git/index"], from: root.path)
      let added = await waitUntil {
        watchers.watchedFolders.contains(root.appendingPathComponent(".git").path)
      }
      XCTAssertTrue(added)
    }
    XCTAssertEqual(watchers.watchedFolders.count, ColumnRefreshWatchers.capacity)
    XCTAssertFalse(
      watchers.isResolved(column, from: roots[0].path), "the evicted folder's resolution is gone")
    watchers.watch(column, triggers: [".git/index"], from: roots[0].path)
    let back = await waitUntil {
      watchers.watchedFolders.contains(roots[0].appendingPathComponent(".git").path)
    }
    XCTAssertTrue(back)
    watchers.stopAll()
  }
}
