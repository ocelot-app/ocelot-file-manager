import XCTest

/// Every folder keeps its own view: sort, mode, icon size and
/// columns per folder, the default for the rest, Apply to All Folders,
/// Reset This Folder, panes in step, search left out, relaunch and rename.
@MainActor
final class FolderViewTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    harness.makeFolderViews()
  }

  override func tearDown() { harness.tearDown() }

  private func go(_ pane: PaneModel, to url: URL) async {
    pane.navigate(to: url)
    await pane.reloadAndWait()
  }

  private func column(_ id: String) throws -> ColumnLayout.Column {
    try XCTUnwrap(ColumnLayout.builtins.first { $0.id == id })
  }

  private func isShown(_ id: String, in pane: PaneModel) -> Bool {
    pane.visibleColumns.contains { $0.id == id }
  }

  func testEachFolderKeepsItsOwnSortModeIconSizeAndColumns() async throws {
    let photos = try harness.dir("Photos")
    let work = try harness.dir("Work")
    let pane = await harness.pane(at: photos)
    pane.setSort(field: .dateModified)
    pane.toggleSortDirection()
    pane.setViewMode(.gridLarge)
    pane.zoom(by: 1)
    await go(pane, to: work)
    XCTAssertEqual(pane.sortSpec.field, .name, "a folder never touched follows the default")
    XCTAssertEqual(pane.viewMode, .list)
    XCTAssertFalse(pane.hasOwnFolderView)
    pane.toggleColumn(try column("kind"))

    await go(pane, to: photos)
    XCTAssertEqual(pane.sortSpec.field, .dateModified)
    XCTAssertFalse(pane.sortSpec.ascending)
    XCTAssertEqual(pane.viewMode, .gridLarge)
    XCTAssertEqual(pane.iconSide, ViewMode.gridLarge.defaultIconSide + ViewMode.zoomStep)
    XCTAssertTrue(isShown("kind", in: pane), "Work's columns stay in Work")
    XCTAssertTrue(pane.hasOwnFolderView)
    await go(pane, to: work)
    XCTAssertFalse(isShown("kind", in: pane))
    XCTAssertEqual(pane.viewMode, .list)
  }

  func testApplyToAllFoldersMakesTheDefaultAndForgetsEveryFolder() async throws {
    let downloads = try harness.dir("Downloads")
    let documents = try harness.dir("Documents")
    let music = try harness.dir("Music")
    let pane = await harness.pane(at: music)
    pane.setViewMode(.gallery)  // Music has its own view
    await go(pane, to: downloads)
    pane.setSort(field: .dateModified)
    pane.toggleColumn(try column("kind"))
    pane.applyViewToAllFolders()
    XCTAssertFalse(pane.hasOwnFolderView, "this folder is now simply the default")
    XCTAssertFalse(pane.canResetFolderView)

    await go(pane, to: documents)
    XCTAssertEqual(
      pane.sortSpec.field, .dateModified, "an untouched folder follows the new default")
    XCTAssertFalse(isShown("kind", in: pane))
    await go(pane, to: music)
    XCTAssertEqual(pane.viewMode, .list, "every folder's own view is forgotten")
    XCTAssertEqual(pane.sortSpec.field, .dateModified)
  }

  func testResetThisFolderToDefault() async throws {
    let work = try harness.dir("Work")
    let other = try harness.dir("Other")
    let pane = await harness.pane(at: work)
    XCTAssertFalse(pane.canResetFolderView, "nothing to reset yet")
    pane.setSort(field: .size)
    XCTAssertTrue(pane.canResetFolderView)
    pane.resetFolderView()
    XCTAssertEqual(pane.sortSpec.field, .name)
    XCTAssertFalse(pane.hasOwnFolderView)
    await go(pane, to: other)
    await go(pane, to: work)
    XCTAssertEqual(pane.sortSpec.field, .name, "forgotten for good")
  }

  func testTwoPanesOnOneFolderStayInStep() async throws {
    let work = try harness.dir("Work")
    let left = await harness.pane(at: work)
    let right = await harness.pane(at: work)
    left.setSort(field: .size)
    left.toggleColumn(try column(ColumnLayout.permissionsID))
    XCTAssertEqual(right.sortSpec.field, .size)
    XCTAssertTrue(isShown(ColumnLayout.permissionsID, in: right))
    XCTAssertTrue(right.hasOwnFolderView)
    left.resetFolderView()
    XCTAssertEqual(right.sortSpec.field, .name)
    XCTAssertFalse(right.hasOwnFolderView)
  }

  func testChangesWhileSearchingAreNotKept() async throws {
    let work = try harness.dir("Work")
    try harness.file("report.txt", in: work)
    let other = try harness.dir("Other")
    let pane = await harness.pane(at: work)
    pane.searchText = "report"
    pane.setSort(field: .size)
    XCTAssertFalse(pane.hasOwnFolderView, "search results are not a folder")
    pane.searchText = ""
    let restored = await waitUntil { pane.sortSpec.field == .name }
    XCTAssertTrue(restored, "the folder's view comes back after the search")
    await go(pane, to: other)
    await go(pane, to: work)
    XCTAssertEqual(pane.sortSpec.field, .name)
  }

  func testViewsSurviveARelaunch() async throws {
    let work = try harness.dir("Work")
    let pane = await harness.pane(at: work)
    pane.setSort(field: .kind)
    pane.setColumnShares(["name": 0.6])
    try XCTUnwrap(harness.folderViews).applyToAllFolders(pane.currentFolderView)
    pane.setSort(field: .size)  // Work's own view, different from the default
    await harness.folderViews?.finishWrites()

    harness.makeFolderViews()  // a new app run on the same database
    let relaunched = await harness.pane(at: work)
    XCTAssertEqual(relaunched.sortSpec.field, .size)
    XCTAssertEqual(relaunched.columnLayout.share(for: "name"), 0.6)
    let fresh = await harness.pane(at: try harness.dir("Fresh"))
    XCTAssertEqual(fresh.sortSpec.field, .kind, "the default survives too")
  }

  func testARenamedFolderKeepsItsViewAndAReplacedOneDoesNot() async throws {
    let work = try harness.dir("Work")
    let pane = await harness.pane(at: work)
    pane.setSort(field: .size)
    await harness.folderViews?.finishWrites()
    let renamed = harness.root.appendingPathComponent("Work 2025", isDirectory: true)
    // outside Ocelot: no rename event reaches the views
    try FileManager.default.moveItem(at: work, to: renamed)
    // a new folder at the old path
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)

    harness.makeFolderViews()  // nothing cached: the database decides
    let atNewName = await harness.pane(at: renamed)
    XCTAssertEqual(atNewName.sortSpec.field, .size, "found by volume and file id")
    let atOldPath = await harness.pane(at: work)
    XCTAssertEqual(atOldPath.sortSpec.field, .name, "another folder: the default")
  }

  func testAPluginColumnSortTravelsWithTheFolder() async throws {
    let work = try harness.dir("Work")
    let pane = await harness.pane(at: work)
    pane.pluginSort = (ColumnID("git.status"), false)
    XCTAssertEqual(pane.currentFolderView.sortField, "plugin:git.status")
    XCTAssertFalse(pane.currentFolderView.ascending)
    let view = pane.currentFolderView
    let other = await harness.pane(at: try harness.dir("Other"))
    other.applyFolderView(view, isOwn: true)
    XCTAssertNil(other.pluginSort, "a plugin column that is not shown never sorts the list")
    XCTAssertEqual(other.sortSpec.field, .name)
  }

  func testWithoutFolderViewsAPaneKeepsOneViewEverywhere() async throws {
    let lone = try PaneHarness()
    defer { lone.tearDown() }
    let a = try lone.dir("A")
    let pane = await lone.pane(at: a)
    pane.setSort(field: .size)
    pane.navigate(to: try lone.dir("B"))
    await pane.reloadAndWait()
    XCTAssertEqual(pane.sortSpec.field, .size)
    XCTAssertFalse(pane.canResetFolderView)
    XCTAssertFalse(pane.canApplyViewToAllFolders)
  }
}
