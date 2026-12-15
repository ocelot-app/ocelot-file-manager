import XCTest

/// Folder sizes without a button: the list measures what is on
/// screen, Properties measure to the end, numbers persist in the cache database.
@MainActor
final class FolderSizesTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func bytes(_ state: PaneModel.FolderSizeState) -> Int64? {
    if case .known(let bytes, _) = state { return bytes }
    return nil
  }

  private func folders(_ names: [String], bytes: Int = 1_000) throws -> [URL] {
    try names.map { name in
      let folder = try harness.dir(name)
      try harness.file("payload", in: folder, bytes: bytes)
      return folder
    }
  }

  private func known(_ pane: PaneModel, _ url: URL) -> Int64? {
    pane.item(withID: url.path).flatMap { bytes(pane.folderSizeState(for: $0)) }
  }

  func testOnlyTheRowsOnScreenAreMeasured() async throws {
    let all = try folders(["a", "b", "c", "d"])
    let pane = await harness.pane()
    let visible = pane.items.filter { ["a", "b"].contains($0.name) }
    pane.visibleItemsChanged(visible)
    let measured = await waitUntil {
      self.known(pane, all[0]) != nil && self.known(pane, all[1]) != nil
    }
    XCTAssertTrue(measured)
    XCTAssertNil(known(pane, all[2]), "off screen: never walked")
    XCTAssertFalse(harness.sizes.isComputing(all[3].path))
    XCTAssertNotEqual(pane.sizeText(for: try XCTUnwrap(pane.item(withID: all[0].path))), "—")
  }

  func testScrollingAwayAndLeavingTheFolderCancelPendingWalks() async throws {
    var heavy: [URL] = []
    for name in ["h1", "h2", "h3"] {
      let folder = try harness.dir(name)
      for index in 0..<300 { try harness.file("f\(index)", in: folder) }
      heavy.append(folder)
    }
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    XCTAssertTrue(
      heavy.allSatisfy { harness.sizes.isComputing($0.path) }, "two running, one queued")
    pane.visibleItemsChanged([])
    XCTAssertFalse(
      heavy.contains { harness.sizes.isComputing($0.path) }, "nobody looks at them any more")

    pane.visibleItemsChanged(pane.items)
    pane.navigate(to: try harness.dir("elsewhere"))
    XCTAssertFalse(
      heavy.contains { harness.sizes.isComputing($0.path) }, "leaving the folder drops its walks")
    _ = await waitUntil { !pane.isLoading }
  }

  func testPropertiesMeasureToTheEndAndReplaceALowerBound() async throws {
    let folder = try folders(["deep"], bytes: 4_000)[0]
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: folder.path))
    harness.sizes.cache.store(
      FolderSizer.Totals(bytes: 1, files: 1, folders: 0, complete: false), for: folder.path,
      mtime: item.modified)
    XCTAssertEqual(
      pane.sizeText(for: item), "> " + Formatters.fileSize.string(fromByteCount: 1),
      "a lower bound reads as one")

    pane.measureForProperties(item)
    let complete = await waitUntil {
      if case .known(let bytes, let complete)? = pane.item(withID: folder.path).map(
        pane.folderSizeState(for:))
      {
        return complete && bytes >= 4_000
      }
      return false
    }
    XCTAssertTrue(complete, "Properties never settle for the list's budgeted number")
  }

  func testPropertiesMeasureAgainAStaleNumberThatWasComplete() async throws {
    let folder = try folders(["grown"], bytes: 4_000)[0]
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: folder.path))
    harness.sizes.cache.store(
      FolderSizeCache.Entry(
        mtime: FolderSizeCache.seconds(item.modified), bytes: 1, files: 1,
        folders: 0, complete: true, stale: true), for: folder.path)
    pane.measureForProperties(item)
    XCTAssertTrue(
      harness.sizes.isComputing(folder.path),
      "a changed folder is counted again, not shown as final")
    let fresh = await waitUntil { self.harness.sizes.cachedEntry(for: item)?.bytes ?? 0 >= 4_000 }
    XCTAssertTrue(fresh)
  }

  func testWithoutBackgroundSizesOnlyPropertiesMeasure() async throws {
    let all = try folders(["a", "b"], bytes: 4_000)
    harness.sizes.backgroundEnabled = false
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    try? await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(harness.sizes.walksStarted, 0, "the list starts no walks")
    XCTAssertNil(known(pane, all[0]))

    pane.measureForProperties(try XCTUnwrap(pane.item(withID: all[0].path)))
    let measured = await waitUntil { (self.known(pane, all[0]) ?? 0) >= 4_000 }
    XCTAssertTrue(
      measured, "the folder shown in Properties is measured and its number reaches the list")
    XCTAssertNil(known(pane, all[1]), "its neighbour is not")
  }

  func testSwitchingBackgroundSizesStopsAndResumesTheList() async throws {
    var heavy: [URL] = []
    for name in ["h1", "h2"] {
      let folder = try harness.dir(name)
      for index in 0..<300 { try harness.file("f\(index)", in: folder) }
      heavy.append(folder)
    }
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    XCTAssertTrue(heavy.allSatisfy { harness.sizes.isComputing($0.path) })
    harness.sizes.backgroundEnabled = false
    XCTAssertFalse(
      heavy.contains { harness.sizes.isComputing($0.path) },
      "switched off: the list's walks stop at once")

    harness.sizes.backgroundEnabled = true
    let measured = await waitUntil(.seconds(10)) {
      heavy.allSatisfy { self.known(pane, $0) != nil }
    }
    XCTAssertTrue(measured, "switched on: the folders on screen are measured without scrolling")
  }

  func testWithoutBackgroundSizesAChangedFolderShowsADash() async throws {
    let folder = try folders(["changed"])[0]
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: folder.path))
    harness.sizes.cache.store(
      FolderSizeCache.Entry(
        mtime: FolderSizeCache.seconds(item.modified), bytes: 9, files: 1,
        folders: 0, complete: true, stale: true), for: folder.path)
    XCTAssertEqual(
      pane.folderSizeState(for: item), .known(9, complete: true),
      "with background sizes it will be re-measured")
    harness.sizes.backgroundEnabled = false
    XCTAssertEqual(
      pane.folderSizeState(for: item), .unknown, "without, nobody would: no outdated number")
    XCTAssertEqual(pane.sizeText(for: item), "—")
  }

  func testThePropertiesSizeLineSaysWhatItKnows() {
    let lower = FolderSizeCache.Entry(
      mtime: 0, bytes: 2_000_000, files: 7, folders: 1, complete: false)
    let exact = FolderSizeCache.Entry(
      mtime: 0, bytes: 2_000_000, files: 7, folders: 1, complete: true)
    let text = Formatters.fileSize.string(fromByteCount: 2_000_000)
    let bigger = Formatters.fileSize.string(fromByteCount: 3_000_000)
    XCTAssertEqual(
      InfoPanelText.folderSize(known: lower, counting: false, live: nil),
      String(localized: "\("> " + text) · \(7) files"), "a lower bound keeps its >")
    XCTAssertEqual(
      InfoPanelText.folderSize(known: exact, counting: false, live: nil),
      String(localized: "\(text) · \(7) files"))
    XCTAssertEqual(
      InfoPanelText.folderSize(known: lower, counting: true, live: nil), "> \(text)…",
      "counting, no report yet: the old lower bound, visibly in progress")
    XCTAssertEqual(
      InfoPanelText.folderSize(known: lower, counting: true, live: 3_000_000), "\(bigger)…")
    XCTAssertEqual(
      InfoPanelText.folderSize(known: nil, counting: true, live: nil),
      String(localized: "Calculating…"))
  }

  /// A recount starts from zero: the known number must not flash "Zero KB…, 64 KB…".
  func testARecountNeverShowsLessThanWhatIsAlreadyKnown() {
    let known = FolderSizeCache.Entry(
      mtime: 0, bytes: 2_000_000, files: 7, folders: 1, complete: true, stale: true)
    let text = Formatters.fileSize.string(fromByteCount: 2_000_000)
    for early: Int64? in [nil, 0, 65_536, 1_999_999] {
      XCTAssertEqual(
        InfoPanelText.folderSize(known: known, counting: true, live: early), "\(text)…",
        "live \(String(describing: early)): the known number stays")
    }
    XCTAssertEqual(
      InfoPanelText.folderSize(known: nil, counting: true, live: 0),
      String(localized: "Calculating…"),
      "nothing known yet: no \"Zero KB…\"")
    XCTAssertEqual(
      InfoPanelText.folderSize(known: nil, counting: true, live: 65_536),
      "\(Formatters.fileSize.string(fromByteCount: 65_536))…")
  }

  func testSizesSurviveARelaunchThroughTheCacheDatabase() async throws {
    let folder = try folders(["kept"], bytes: 2_000)[0]
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil { self.known(pane, folder) != nil }
    await harness.sizes.flushNow()

    // A new service over the same database, with an empty memory cache: the next launch.
    let store = try FolderSizeStore(fileURL: harness.cacheDatabaseURL)
    let relaunched = FolderSizeService(store: store)
    let fresh = harness.makePane(at: harness.root)
    fresh.folderSizes = relaunched
    relaunched.onChange = { fresh.folderSizesDidChange($0) }
    await fresh.reloadAndWait()
    let restored = await waitUntil { self.known(fresh, folder) != nil }
    XCTAssertTrue(restored, "the stored number came back without a walk")
    XCTAssertFalse(relaunched.isComputing(folder.path))
  }

  func testAChangeDeepInsideMakesTheFolderStaleAndItIsMeasuredAgain() async throws {
    let outer = try harness.dir("outer")
    let inner = try harness.dir("inner", in: outer)
    try harness.file("f", in: inner, bytes: 100)
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil { self.known(pane, outer) != nil }
    let before = try XCTUnwrap(known(pane, outer))
    try harness.file("g", in: inner, bytes: 50_000)
    harness.sizes.invalidate([inner])  // what an operation, a watcher or FSEvents does
    XCTAssertEqual(known(pane, outer), before, "the old number stays on screen while it is stale")
    let updated = await waitUntil(.seconds(12)) {
      (self.known(pane, outer) ?? 0) >= before + 50_000
    }
    XCTAssertTrue(updated, "measured again once its turn came")
  }

  func testRenamingAFolderKeepsItsSizeWithoutAWalk() async throws {
    let folder = try folders(["before"], bytes: 3_000)[0]
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil { self.known(pane, folder) != nil }
    pane.selection = [folder.path]
    pane.beginRename()
    pane.commitRename("after")
    let renamed = harness.root.appendingPathComponent("after")
    let kept = await waitUntil { self.known(pane, renamed) != nil }
    XCTAssertTrue(kept)
    XCTAssertFalse(harness.sizes.isComputing(renamed.path))
  }

  func testNoWalkStartsWhileACopyRuns() async throws {
    let folder = try folders(["waiting"])[0]
    var busy = true
    harness.sizes.isPaused = { busy }
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    try? await Task.sleep(for: .milliseconds(300))
    XCTAssertNil(known(pane, folder), "paused: queued, not walked")
    busy = false
    let resumed = await waitUntil { self.known(pane, folder) != nil }
    XCTAssertTrue(resumed)
  }

  func testOnlyTheListShowsSizesAndSortingUsesThem() async throws {
    try harness.file("x", in: try harness.dir("big"), bytes: 300_000)
    try harness.file("y", in: try harness.dir("small"), bytes: 100)
    try harness.file("mid.txt", bytes: 50_000)
    let pane = await harness.pane()
    pane.sortSpec = SortSpec(field: .size, ascending: true, dirsFirst: false)
    pane.visibleItemsChanged(pane.items)
    let resorted = await waitUntil { pane.items.map(\.name) == ["small", "mid.txt", "big"] }
    XCTAssertTrue(resorted, "\(pane.items.map(\.name))")

    pane.setViewMode(.gridMedium)
    pane.visibleItemsChanged(pane.items)
    XCTAssertTrue(
      pane.items.allSatisfy { !harness.sizes.isComputing($0.id) }, "grid and gallery show no sizes")
  }
}

/// Idle finishing: lower bounds on screen become exact
/// numbers when nothing else is going on.
@MainActor
final class FolderSizeFinishingTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func heavyFolder(_ name: String, files: Int = 300) throws -> URL {
    let folder = try harness.dir(name)
    let inner = try harness.dir("inner", in: folder)
    for index in 0..<files { try harness.file("f\(index)", in: inner, bytes: 10) }
    return folder
  }

  private func state(_ pane: PaneModel, _ url: URL) -> PaneModel.FolderSizeState? {
    pane.item(withID: url.path).map(pane.folderSizeState(for:))
  }

  func testALowerBoundOnScreenIsFinishedWhenIdle() async throws {
    let folder = try heavyFolder("big")
    harness.sizes.listingBudget = FolderSizer.Budget(maxEntries: 50, maxDuration: .infinity)
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    let finished = await waitUntil {
      if case .known(_, let complete)? = self.state(pane, folder) { return complete }
      return false
    }
    XCTAssertTrue(finished, "the budgeted lower bound was replaced by the full number")
    if case .known(let bytes, _)? = state(pane, folder) {
      XCTAssertGreaterThanOrEqual(bytes, 3_000)
    }
  }

  func testAFolderTooBigForTheFinishingBudgetStaysALowerBoundAndIsNotRetried() async throws {
    let folder = try heavyFolder("huge")
    harness.sizes.listingBudget = FolderSizer.Budget(maxEntries: 50, maxDuration: .infinity)
    harness.sizes.finishingBudget = FolderSizer.Budget(maxEntries: 120, maxDuration: .infinity)
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    let settled = await waitUntil(.seconds(10)) {
      guard case .known(_, false)? = self.state(pane, folder) else { return false }
      return !self.harness.sizes.isComputing(folder.path)
    }
    XCTAssertTrue(settled, "a lower bound is shown once finishing gives up")
    // long enough for a retry to start
    try? await Task.sleep(for: harness.sizes.timing.revisitDelay * 2)
    guard case .known(_, let complete)? = state(pane, folder) else {
      return XCTFail("a lower bound is shown")
    }
    XCTAssertFalse(complete)
    XCTAssertFalse(
      harness.sizes.isComputing(folder.path), "given up for this session: no endless retry loop")
  }

  func testACopyInterruptsFinishingAndItResumesAfterwards() async throws {
    // Big enough that finishing is still walking when the copy starts.
    let folder = try harness.dir("resume")
    for index in 0..<40 {
      let dir = try harness.dir("d\(index)", in: folder)
      for file in 0..<500 {
        FileManager.default.createFile(
          atPath: dir.appendingPathComponent("f\(file)").path, contents: nil)
      }
    }
    harness.sizes.listingBudget = FolderSizer.Budget(maxEntries: 50, maxDuration: .infinity)
    var copying = false
    harness.sizes.isPaused = { copying }
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    let walking = await waitUntil {
      if case .known(_, false)? = self.state(pane, folder) {
        return self.harness.sizes.isComputing(folder.path)
      }
      return false
    }
    XCTAssertTrue(walking, "finishing is running on the lower bound")
    copying = true
    harness.sizes.interruptBackgroundWork()  // what OperationCenter.onStart does
    XCTAssertFalse(harness.sizes.isComputing(folder.path), "the disk is free for the copy")
    // The interrupted walk returns while the copy still runs: that is when the
    // bug hid (nothing was queued, so nothing was retried after the pause).
    try? await Task.sleep(for: .milliseconds(500))
    copying = false
    let finished = await waitUntil(.seconds(10)) {
      if case .known(_, let complete)? = self.state(pane, folder) { return complete }
      return false
    }
    XCTAssertTrue(finished, "finishing resumed once the copy was over")
  }

  /// A folder that changes all the time (~/Documents under sync) used to be
  /// re-walked with the quick budget forever and stay at "> 2 GB": idle
  /// finishing leaves stale numbers alone.
  func testAFolderThatKeepsChangingStillGetsPastItsLowerBound() async throws {
    let folder = try heavyFolder("churn", files: 600)
    harness.sizes.listingBudget = FolderSizer.Budget(maxEntries: 50, maxDuration: .infinity)
    harness.sizes.timing.minimumRewalkInterval = 0.1
    let pane = await harness.pane()
    // Start from what such a folder shows: a stale lower bound. (Waiting for
    // the first walk to produce it races idle finishing on a tree this small.)
    let item = try XCTUnwrap(pane.item(withID: folder.path))
    harness.sizes.cache.store(
      FolderSizeCache.Entry(
        mtime: FolderSizeCache.seconds(item.modified), bytes: 500, files: 50,
        folders: 0, complete: false, stale: true), for: folder.path)
    let writer = Task { @MainActor [sizes = harness.sizes] in
      while !Task.isCancelled {
        sizes.invalidate([folder.appendingPathComponent("inner")])
        try? await Task.sleep(for: .milliseconds(20))
      }
    }
    defer { writer.cancel() }
    pane.visibleItemsChanged(pane.items)
    let finished = await waitUntil(.seconds(10)) {
      if case .known(let bytes, true)? = self.state(pane, folder) { return bytes >= 6_000 }
      return false
    }
    XCTAssertTrue(
      finished, "the stale lower bound was re-walked to the end, not within the quick budget again")
  }

  func testOnlyOneLongWalkRunsAtATime() async throws {
    let first = try heavyFolder("first")
    let second = try harness.dir("second")
    try harness.file("payload", in: second, bytes: 10)
    let pane = await harness.pane()
    for folder in [first, second] {
      let item = try XCTUnwrap(pane.item(withID: folder.path))
      harness.sizes.cache.store(
        FolderSizeCache.Entry(
          mtime: FolderSizeCache.seconds(item.modified), bytes: 1, files: 1,
          folders: 0, complete: true, stale: true), for: folder.path)
    }
    pane.visibleItemsChanged(pane.items)
    XCTAssertTrue(
      harness.sizes.isComputing(first.path) && harness.sizes.isComputing(second.path),
      "both are due")
    XCTAssertEqual(
      harness.sizes.runningCount, 1,
      "the second long walk waits: the other slot stays for new folders")
  }

  func testScrollingAwayStopsFinishing() async throws {
    let folder = try heavyFolder("away", files: 2_000)
    harness.sizes.listingBudget = FolderSizer.Budget(maxEntries: 50, maxDuration: .infinity)
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil {
      if case .known? = self.state(pane, folder) { return true }
      return false
    }
    pane.visibleItemsChanged([])
    XCTAssertFalse(harness.sizes.isComputing(folder.path))
  }
}
