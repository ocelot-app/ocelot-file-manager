import XCTest

/// FSEvents against the per-test sandbox (the app watches "/").
@MainActor
final class FileSystemEventsTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Collects batches from the stream's queue.
  private final class Inbox: @unchecked Sendable {
    // `events` is only touched under `lock`.
    private let lock = NSLock()
    private var events: [FileSystemEvents.Event] = []
    func add(_ batch: [FileSystemEvents.Event]) {
      lock.lock()
      events += batch
      lock.unlock()
    }
    var all: [FileSystemEvents.Event] {
      lock.lock()
      defer { lock.unlock() }
      return events
    }
  }

  private func sees(_ inbox: Inbox, _ folder: URL) -> Bool {
    inbox.all.contains {
      FileSystemChanges.aliases(of: $0.path).contains(folder.path)
        || URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path
          == folder.resolvingSymlinksInPath().path
    }
  }

  func testAChangeDeepInsideIsReportedForItsFolder() async throws {
    let deep = try harness.dir("a/b/c")
    let inbox = Inbox()
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) { inbox.add($0) }
    stream.start(paths: [harness.root.path], since: nil, excluding: [])
    defer { stream.stop() }
    try harness.file("new.txt", in: deep)
    let seen = await waitUntil { self.sees(inbox, deep) }
    XCTAssertTrue(seen, "\(inbox.all.map(\.path))")
  }

  /// Finder tags set by another app change no directory entry, so the pane's
  /// kqueue watcher never fires; the listing used to keep the old tags until
  /// a manual reload.
  func testTagsSetByAnotherAppReachTheListing() async throws {
    let file = try harness.file("doc.txt")
    let pane = await harness.pane()
    let registry = PaneRegistry()
    registry.register(pane)
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) { batch in
      Task { @MainActor in registry.fileSystemChanged(batch) }
    }
    stream.start(paths: [harness.root.path], since: nil, excluding: [])
    defer { stream.stop() }
    try? await Task.sleep(for: .milliseconds(300))  // the stream is running before the change
    try (file as NSURL).setResourceValue(["Red", "elsewhere"] as NSArray, forKey: .tagNamesKey)
    let shown = await waitUntil { pane.item(withID: file.path)?.tagNames == ["Red", "elsewhere"] }
    XCTAssertTrue(shown, "the listing picked up the new tags without a manual reload")
  }

  func testOnlyPanesShowingAReportedFolderReList() async throws {
    let other = try harness.dir("other")
    let file = try harness.file("doc.txt", in: other)
    let pane = await harness.pane(at: other)
    let registry = PaneRegistry()
    registry.register(pane)
    // A tag change: invisible to the kqueue watcher, so only these events can re-list.
    try (file as NSURL).setResourceValue(["Blue"] as NSArray, forKey: .tagNamesKey)
    registry.fileSystemChanged([
      FileSystemEvents.Event(
        path: harness.root.path + "/", id: 1, subtreeChanged: false,
        historyDone: false, idsWrapped: false)
    ])
    try? await Task.sleep(for: .milliseconds(600))
    XCTAssertEqual(
      pane.item(withID: file.path)?.tagNames, [],
      "an event for the parent folder does not re-list this one")
    registry.fileSystemChanged([
      FileSystemEvents.Event(
        path: harness.root.path + "/", id: 2, subtreeChanged: true,
        historyDone: false, idsWrapped: false)
    ])
    let relisted = await waitUntil { pane.item(withID: file.path)?.tagNames == ["Blue"] }
    XCTAssertTrue(relisted, "a whole-subtree event covers the folders inside")
  }

  func testHistoryIsReplayedFromAStoredEventAndEndsWithHistoryDone() async throws {
    let folder = try harness.dir("history")
    let before = FileSystemEvents.currentEventID
    try harness.file("made-while-closed.txt", in: folder)
    try? await Task.sleep(for: .milliseconds(300))  // let the system log it
    let inbox = Inbox()
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) { inbox.add($0) }
    stream.start(paths: [harness.root.path], since: before, excluding: [])
    defer { stream.stop() }
    let replayed = await waitUntil {
      self.sees(inbox, folder) && inbox.all.contains(where: \.historyDone)
    }
    XCTAssertTrue(replayed, "\(inbox.all)")
  }

  func testExcludedFoldersStaySilent() async throws {
    let excluded = try harness.dir("own-cache")
    let watchedFolder = try harness.dir("watched")
    let inbox = Inbox()
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) { inbox.add($0) }
    stream.start(paths: [harness.root.path], since: nil, excluding: [excluded.path])
    defer { stream.stop() }
    try harness.file("cache-write", in: excluded)
    try harness.file("real-change", in: watchedFolder)
    let seenWatched = await waitUntil { self.sees(inbox, watchedFolder) }
    XCTAssertTrue(seenWatched, "the stream works")
    XCTAssertFalse(sees(inbox, excluded), "the app's own cache writes never wake it up")
  }

  func testAChangeOnDiskReachesTheSizeOnScreen() async throws {
    let outer = try harness.dir("outer")
    let inner = try harness.dir("inner", in: outer)
    try harness.file("f", in: inner, bytes: 100)
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) {
      [sizes = harness.sizes] batch in Task { @MainActor in sizes.handle(batch) }
    }
    await harness.sizes.watchFileSystem(with: stream, paths: [harness.root.path], excluding: [])
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil {
      pane.item(withID: outer.path).map(pane.folderSizeState(for:)).map {
        if case .known = $0 { return true }
        return false
      } ?? false
    }
    guard
      case .known(let before, _)? = pane.item(withID: outer.path).map(pane.folderSizeState(for:))
    else { return XCTFail("measured") }

    // Another app writes deep inside; no pane watches `inner`.
    FileManager.default.createFile(
      atPath: inner.appendingPathComponent("from-another-app").path, contents: Data(count: 80_000))
    let updated = await waitUntil(.seconds(15)) {
      if case .known(let bytes, _)? = pane.item(withID: outer.path).map(pane.folderSizeState(for:))
      {
        return bytes >= before + 80_000
      }
      return false
    }
    XCTAssertTrue(updated, "FSEvents made the number stale and it was measured again")
    stream.stop()
  }

  func testConstantChangesDoNotCauseAWalkLoop() async throws {
    let busy = try harness.dir("busy")
    try harness.file("seed", in: busy)
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil {
      pane.item(withID: busy.path).map {
        if case .known = pane.folderSizeState(for: $0) { return true }
        return false
      } ?? false
    }
    let walksBefore = harness.sizes.walksStarted
    // Twenty changes in quick succession, as a build or a browser cache would
    // cause, then as long again as the minimum re-walk interval (fast timing).
    for index in 0..<20 {
      try harness.file("w\(index)", in: busy)
      harness.sizes.invalidate([busy])
      try? await Task.sleep(for: .milliseconds(10))
    }
    try? await Task.sleep(for: .seconds(harness.sizes.timing.minimumRewalkInterval * 0.8))
    XCTAssertLessThanOrEqual(
      harness.sizes.walksStarted - walksBefore, 2, "re-walks are rate limited, not one per change")
  }

  func testWithoutUsableHistoryEveryStoredSizeIsForgotten() async throws {
    let store = try FolderSizeStore(
      fileURL: harness.cacheDatabaseURL.deletingLastPathComponent().appendingPathComponent(
        "other.sqlite"))
    try await store.upsert([
      FolderSizeStore.Row(
        path: "/x", volume: "V", mtime: 1, bytes: 1, files: 1, folders: 0, complete: true)
    ])
    try await store.setMetaValue("12345", for: FileSystemChanges.Key.lastEventID)
    try await store.setMetaValue("NOT-THIS-DISK", for: FileSystemChanges.Key.volumeUUID)
    let service = FolderSizeService(store: store)
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) { _ in }
    await service.watchFileSystem(with: stream, paths: [harness.root.path], excluding: [])
    stream.stop()
    let left = try await store.count()
    XCTAssertEqual(left, 0, "sizes from another event database are never trusted")
    let position = try await store.metaValue(FileSystemChanges.Key.lastEventID)
    XCTAssertNotEqual(position, "12345", "listening starts from now")
    XCTAssertTrue(service.historyReady)
  }

  func testStoredRowsWaitForTheReplayBeforeTheyAreShown() async throws {
    let folder = try harness.dir("shown")
    let item = FileItem(url: folder, isDirectory: true, modified: Date())
    let store = try FolderSizeStore(
      fileURL: harness.cacheDatabaseURL.deletingLastPathComponent().appendingPathComponent(
        "replay.sqlite"))
    try await store.setMetaValue(
      String(FileSystemEvents.currentEventID), for: FileSystemChanges.Key.lastEventID)
    if let volume = FileSystemEvents.eventDatabaseID(for: harness.root.path) {
      try await store.setMetaValue(volume, for: FileSystemChanges.Key.volumeUUID)
    }
    let service = FolderSizeService(store: store)
    let stream = FileSystemEvents(latency: FileSystemEvents.testLatency) { batch in
      Task { @MainActor in service.handle(batch) }
    }
    await service.watchFileSystem(with: stream, paths: [harness.root.path], excluding: [])
    defer { stream.stop() }
    XCTAssertFalse(service.historyReady, "replaying")
    service.listingLoaded([item], in: harness.root)  // deferred, not read from the store yet
    let done = await waitUntil(.seconds(12)) { service.historyReady }
    XCTAssertTrue(done, "the replay ends (HistoryDone) or times out into a fresh start")
  }

  /// Found in the running app: on a live system FSEvents batches arrive every
  /// couple of seconds from all over the disk, and a debounce that restarted
  /// on every batch never fired — stale sizes were never measured again.
  func testUnrelatedEventsFasterThanTheRevisitDelayDoNotStarveTheRewalk() async throws {
    let outer = try harness.dir("outer")
    let inner = try harness.dir("inner", in: outer)
    try harness.file("f", in: inner, bytes: 100)
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    _ = await waitUntil {
      pane.item(withID: outer.path).map {
        if case .known = pane.folderSizeState(for: $0) { return true }
        return false
      } ?? false
    }
    guard
      case .known(let before, _)? = pane.item(withID: outer.path).map(pane.folderSizeState(for:))
    else { return XCTFail("measured") }
    FileManager.default.createFile(
      atPath: inner.appendingPathComponent("new").path, contents: Data(count: 60_000))
    harness.sizes.handle([
      FileSystemEvents.Event(
        path: "/private" + inner.path + "/", id: 1, subtreeChanged: false,
        historyDone: false, idsWrapped: false)
    ])
    // Noise from elsewhere on the disk, faster than the revisit delay (fast timing: 300 ms).
    let noise = Task { @MainActor [sizes = harness.sizes] in
      var id: UInt64 = 2
      while !Task.isCancelled {
        sizes.handle([
          FileSystemEvents.Event(
            path: "/private/var/log/system.log", id: id, subtreeChanged: false,
            historyDone: false, idsWrapped: false)
        ])
        id += 1
        try? await Task.sleep(for: .milliseconds(80))
      }
    }
    defer { noise.cancel() }
    let updated = await waitUntil(.seconds(12)) {
      if case .known(let bytes, _)? = pane.item(withID: outer.path).map(pane.folderSizeState(for:))
      {
        return bytes >= before + 60_000
      }
      return false
    }
    XCTAssertTrue(updated, "the stale size was measured again despite the constant noise")
  }
}

/// Seen in the app (home folder): busy folders (Library, caches) stayed at
/// "—" — a change arrived while they were being walked, the result was
/// thrown away and nothing asked again.
@MainActor
final class BusyFolderSizeTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testAFolderThatChangesWhileItIsWalkedStillGetsANumber() async throws {
    let busy = try harness.dir("busy")
    for index in 0..<30 {
      let dir = try harness.dir("d\(index)", in: busy)
      for file in 0..<400 {
        FileManager.default.createFile(
          atPath: dir.appendingPathComponent("f\(file)").path, contents: nil)
      }
    }
    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    let walking = await waitUntil { self.harness.sizes.isComputing(busy.path) }
    XCTAssertTrue(walking)
    // Another app keeps writing inside (as in ~/Library): a change during every walk.
    let writer = Task { @MainActor [sizes = harness.sizes] in
      while !Task.isCancelled {
        sizes.invalidate([busy.appendingPathComponent("d3")])
        try? await Task.sleep(for: .milliseconds(5))  // faster than one walk of the tree
      }
    }
    defer { writer.cancel() }
    let shown = await waitUntil(.seconds(10)) {
      guard let item = pane.item(withID: busy.path) else { return false }
      if case .known = pane.folderSizeState(for: item) { return true }
      return false
    }
    XCTAssertTrue(
      shown, "a busy folder shows a number (stale, then refreshed), never a permanent dash")
    let walksAfterNumber = harness.sizes.walksStarted
    try? await Task.sleep(for: .seconds(harness.sizes.timing.minimumRewalkInterval))
    XCTAssertLessThanOrEqual(
      harness.sizes.walksStarted - walksAfterNumber, 1, "and it is not walked in a loop")
  }
}
