import XCTest

/// The session in UserDefaults: one throw-away defaults domain per test,
/// removed afterwards.
final class PersistenceServiceTests: XCTestCase {
  var sandbox: Sandbox!
  var suiteName = ""
  var defaults: UserDefaults!

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    // a file here, never ~/Library/Preferences
    suiteName = sandbox.root.appendingPathComponent("session.plist").path
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    sandbox.tearDown()
  }

  private func service() -> PersistenceService {
    PersistenceService(defaults: defaults)
  }

  private func tab(_ path: String, panes: Int = 1) -> TabSnapshot {
    TabSnapshot(
      panes: (0..<panes).map { _ in PaneSnapshot(path: path, viewMode: "list") }, layout: "single",
      activePaneIndex: 0)
  }

  func testRoundTripAndNothingSavedYet() throws {
    let persistence = service()
    XCTAssertNil(try persistence.load())
    let state = AppSaveState(
      favorites: ["/tmp/a"],
      windows: [
        WindowSnapshot(
          tabs: [
            TabSnapshot(
              panes: [
                PaneSnapshot(path: "/tmp", viewMode: "list"),
                PaneSnapshot(path: "/usr", viewMode: "gridMedium"),
              ],
              layout: "twoVertical", activePaneIndex: 1)
          ],
          activeTabIndex: 0)
      ],
      moduleLists: ["shelf": [BookmarkedPath(path: "/tmp/x.txt", bookmark: Data([1, 2, 3]))]])
    try persistence.save(state)
    XCTAssertEqual(try persistence.load(), state)
  }

  func testModuleListKeysAreShortIdentifiersAndTheirNumberIsCapped() {
    var lists: [String: [BookmarkedPath]] = [
      "": [BookmarkedPath(path: "/a")],
      "has space": [BookmarkedPath(path: "/a")],
      "ключ": [BookmarkedPath(path: "/a")],
      String(repeating: "k", count: SessionLimits.maxModuleKeyBytes + 1): [
        BookmarkedPath(path: "/a")
      ],
    ]
    for index in 0..<(SessionLimits.maxModuleLists + 3) {
      lists["list\(index)"] = [BookmarkedPath(path: "/a"), BookmarkedPath(path: "relative")]
    }
    let capped = SessionLimits.apply(AppSaveState(moduleLists: lists)).moduleLists
    XCTAssertEqual(capped.count, SessionLimits.maxModuleLists)
    XCTAssertTrue(capped.keys.allSatisfy { $0.hasPrefix("list") }, "\(capped.keys)")
    XCTAssertTrue(capped.values.allSatisfy { $0.map(\.path) == ["/a"] }, "invalid paths dropped")
  }

  func testANewerSessionIsRefusedAndADamagedPartIsDropped() throws {
    let persistence = service()
    try persistence.save(
      AppSaveState(
        favorites: ["/tmp/a"], windows: [WindowSnapshot(tabs: [tab("/tmp")], activeTabIndex: 0)]))
    defaults.set(Data("garbage".utf8), forKey: PersistenceService.Key.windows)
    let loaded = try persistence.load()
    XCTAssertEqual(loaded?.favorites, ["/tmp/a"], "the rest of the session survives a damaged part")
    XCTAssertEqual(loaded?.windows, [])
    defaults.set(99, forKey: PersistenceService.Key.version)
    XCTAssertThrowsError(try persistence.load(), "a newer format is refused instead of half-read")
  }

  func testListsAreCappedAndInvalidPathsDropped() throws {
    let favorites =
      (0..<250).map { "/f\($0)" } + [
        "relative", "/dup", "/dup", "/" + String(repeating: "x", count: 2_000),
      ]
    let tabs = (0..<70).map { tab("/t\($0)") }
    let windows = (0..<15).map { _ in WindowSnapshot(tabs: tabs, activeTabIndex: 65) }
    let list = (0..<400).map { BookmarkedPath(path: "/s\($0)") } + [BookmarkedPath(path: "nope")]
    let capped = SessionLimits.apply(
      AppSaveState(favorites: favorites, windows: windows, moduleLists: ["shelf": list]))
    XCTAssertEqual(capped.favorites.count, SessionLimits.maxFavorites)
    XCTAssertTrue(
      capped.favorites.allSatisfy {
        $0.hasPrefix("/") && $0.utf8.count <= SessionLimits.maxPathBytes
      })
    XCTAssertEqual(capped.windows.count, SessionLimits.maxWindows)
    let first = try XCTUnwrap(capped.windows.first)
    XCTAssertEqual(first.tabs.count, SessionLimits.maxTabsPerWindow)
    XCTAssertEqual(
      first.tabs[first.activeTabIndex].panes.first?.path, "/t65",
      "the active tab always survives the cut")
    XCTAssertEqual(capped.moduleLists["shelf"]?.count, SessionLimits.maxModuleListItems)
  }

  func testTabsWithNothingRestorableAreDroppedAndIndexesStayInRange() {
    let window = WindowSnapshot(
      tabs: [
        tab("relative"),
        TabSnapshot(
          panes: [PaneSnapshot(path: "/ok", viewMode: "list")],
          layout: "single", activePaneIndex: 7),
      ],
      activeTabIndex: 1)
    let capped = SessionLimits.apply(
      AppSaveState(windows: [window, WindowSnapshot(tabs: [tab("bad")], activeTabIndex: 0)]))
    XCTAssertEqual(capped.windows.count, 1, "a window with no valid tab is not restored")
    XCTAssertEqual(capped.windows[0].tabs.count, 1)
    XCTAssertEqual(capped.windows[0].activeTabIndex, 0)
    XCTAssertEqual(
      capped.windows[0].tabs[0].activePaneIndex, 0, "an out-of-range pane index is clamped")
  }

  func testAnOversizedSessionDropsModuleListBookmarksFirstAndStaysUnderBudget() throws {
    // Each bookmark differs (a binary plist stores identical data once) and fits the per-item limit.
    let list = (0..<300).map { index in
      BookmarkedPath(
        path: "/s\(index)",
        bookmark: Data(repeating: UInt8(index % 256), count: 59_000) + Data("\(index)".utf8))
    }
    let capped = SessionLimits.apply(AppSaveState(favorites: ["/a"], moduleLists: ["shelf": list]))
    let kept = try XCTUnwrap(capped.moduleLists["shelf"])
    XCTAssertEqual(kept.count, 300, "paths are kept")
    XCTAssertTrue(kept.allSatisfy { $0.bookmark == nil }, "bookmarks went to fit the budget")
    XCTAssertLessThanOrEqual(SessionLimits.encodedSize(capped), SessionLimits.budgetBytes)

    let persistence = service()
    try persistence.save(
      AppSaveState(moduleLists: [
        "shelf": [BookmarkedPath(path: "/big", bookmark: Data(count: 200_000))]
      ]))
    XCTAssertNil(
      try persistence.load()?.moduleLists["shelf"]?.first?.bookmark,
      "a single oversized bookmark is never stored")
  }
}
