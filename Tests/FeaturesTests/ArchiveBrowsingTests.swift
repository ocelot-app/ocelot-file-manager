import XCTest

/// Archives as folders, from the pane's point of view.
@MainActor
final class ArchiveBrowsingTests: XCTestCase {
  var harness: PaneHarness!
  var zip: URL!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    let src = try harness.dir("src")
    try harness.file("a.txt", in: src, bytes: 5)
    try harness.file("notes.md", in: src, bytes: 7)
    try harness.file("deep.txt", in: try harness.dir("sub", in: src), bytes: 3)
    zip = try harness.zip(src, as: "x.zip")
  }
  override func tearDown() { harness.tearDown() }

  /// `open` navigates at once; the listing lands when the load finishes.
  private func paneInsideZip() async -> PaneModel {
    let pane = await harness.pane()
    pane.open([zip.path])
    _ = await waitUntil {
      pane.isInsideArchive && !pane.isLoading && pane.items.contains { $0.name == "a.txt" }
    }
    return pane
  }

  func testEnteringAZipListsItsContentsReadOnlyAndUpSelectsTheArchive() async throws {
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.items.first { $0.name == "x.zip" })
    XCTAssertTrue(item.isArchive && item.canEnter && !item.isNavigable)

    pane.open([item.id])
    let entered = await waitUntil {
      pane.isInsideArchive && !pane.isLoading && pane.items.contains { $0.name == "a.txt" }
    }
    XCTAssertTrue(entered)
    XCTAssertEqual(pane.currentURL, ArchiveURL.root(of: zip))
    XCTAssertTrue(pane.isInsideArchive)
    XCTAssertEqual(
      pane.items.map(\.name), ["sub", "a.txt", "notes.md"], "folders first, then files")
    XCTAssertFalse(pane.directoryWritable, "nothing inside an archive is writable")
    XCTAssertFalse(pane.canPaste)
    XCTAssertEqual(pane.title, "x.zip")
    XCTAssertEqual(
      pane.sessionPath, harness.root.standardizedFileURL.path,
      "the session remembers the archive's folder")
    XCTAssertNil(pane.watcher, "no watcher inside an archive")

    let sub = try XCTUnwrap(pane.items.first { $0.name == "sub" })
    pane.open([sub.id])
    let deeper = await waitUntil { pane.items.map(\.name) == ["deep.txt"] }
    XCTAssertTrue(deeper)
    XCTAssertTrue(pane.canGoUp)
    pane.goUp()
    await pane.reloadAndWait()
    XCTAssertEqual(pane.currentURL, ArchiveURL.root(of: zip))
    XCTAssertEqual(pane.selection, [sub.id], "Up re-selects the folder we left")
    pane.goUp()
    await pane.reloadAndWait()
    XCTAssertEqual(
      pane.currentURL, harness.root.standardizedFileURL, "Up from the root leaves the archive")
    XCTAssertEqual(pane.selection, [zip.standardizedFileURL.path], "…with the archive selected")
  }

  func testMutationsInsideAnArchiveAreRefusedWithAMessage() async throws {
    let pane = await paneInsideZip()
    pane.createNewFolder()
    let refused = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(refused)
    XCTAssertTrue(pane.alertMessage?.contains("read-only") ?? false, pane.alertMessage ?? "")
    XCTAssertEqual(pane.items.count, 3, "the listing is untouched")
  }

  func testSearchInsideAnArchiveFiltersTheIndex() async throws {
    let pane = await paneInsideZip()
    pane.searchFilters.field = .contents  // not available inside: the pane falls back to names
    pane.searchText = "*.txt"
    let done = await waitUntil { !pane.isSearchRunning && pane.items.count == 2 }
    XCTAssertTrue(done, "\(pane.items.map(\.name)) error=\(pane.alertMessage ?? "-")")
    XCTAssertEqual(pane.items.map(\.name).sorted(), ["a.txt", "deep.txt"])
    XCTAssertTrue(pane.items.allSatisfy { ArchiveURL.isArchiveURL($0.url) })
  }

  func testLocalCopiesAndThePasswordPrompt() async throws {
    let locked = try harness.zip(
      harness.root.appendingPathComponent("src"), as: "locked.zip", password: "pw")
    let pane = await harness.pane()
    pane.open([locked.path])
    let entered = await waitUntil {
      pane.isInsideArchive && !pane.isLoading && pane.items.contains { $0.name == "a.txt" }
    }
    XCTAssertTrue(entered, "a protected zip lists without a password")
    let entry = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })

    var retried = 0
    let first = try await pane.localURLs(for: [entry.url], retry: { retried += 1 })
    XCTAssertNil(first, "the first attempt asks for the password instead of failing")
    let prompt = try XCTUnwrap(pane.passwordPrompt)
    XCTAssertEqual(prompt.archive.lastPathComponent, "locked.zip")
    pane.submitPassword("pw", for: prompt)
    XCTAssertNil(pane.passwordPrompt)
    XCTAssertEqual(retried, 1, "the original action runs again")
    let second = try await pane.localURLs(for: [entry.url], retry: {})
    let local = try XCTUnwrap(second?.first)
    XCTAssertTrue(local.isFileURL)
    XCTAssertEqual(try Data(contentsOf: local).count, 5)
  }

  func testExtractToHereCreatesAFolderNextToTheArchive() async throws {
    let pane = await harness.pane()
    pane.selection = [zip.path]
    pane.extractSelectionHere()
    let folder = harness.root.appendingPathComponent("x")
    let extracted = await waitUntil {
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("sub/deep.txt").path)
        && !pane.isMutating
    }
    XCTAssertTrue(extracted, pane.alertMessage ?? "")
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a.txt")).count, 5)
    XCTAssertTrue(harness.undo.canUndo, "the extraction is undoable")
    await pane.reloadAndWait()
    XCTAssertEqual(pane.selection, [folder.standardizedFileURL.path], "the new folder is selected")
    XCTAssertEqual(
      PaneModel.extractionFolderName(for: URL(fileURLWithPath: "/a/report.tar.gz")), "report")
    XCTAssertEqual(
      PaneModel.extractionFolderName(for: URL(fileURLWithPath: "/a/photos.zip")), "photos")
  }

  /// A link is not extracted, and the user hears it from every way out of
  /// the archive: Extract to Here, Copy, a drag.
  func testWhatStaysInTheArchiveIsSaid() async throws {
    let source = try harness.dir("link-src")
    let docs = try harness.dir("docs", in: source)
    try harness.file("a.txt", in: docs, bytes: 5)
    try FileManager.default.createSymbolicLink(
      atPath: docs.appendingPathComponent("link").path, withDestinationPath: "a.txt")
    let archive = try harness.zip(source, as: "links.zip")
    let pane = await harness.pane()
    pane.selection = [archive.path]
    pane.extractSelectionHere()
    let said = await waitUntil { pane.alertMessage != nil && !pane.isMutating }
    XCTAssertTrue(said)
    XCTAssertTrue(pane.alertMessage?.contains("docs/link") ?? false, pane.alertMessage ?? "")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: harness.root.appendingPathComponent("links/docs/a.txt").path))
    XCTAssertTrue(harness.undo.canUndo)

    let folder = ArchiveURL.url(archiveFile: archive, innerPath: "docs")
    pane.alertMessage = nil
    _ = try await pane.localURLs(for: [folder], retry: {})
    let saidForACopy = await waitUntil { pane.alertMessage?.contains("docs/link") ?? false }
    XCTAssertTrue(saidForACopy)
    pane.alertMessage = nil
    _ = try await pane.localCopyForDrag(folder)
    XCTAssertTrue(pane.alertMessage?.contains("docs/link") ?? false)
  }

  func testTheTextAboutLeftOutItemsNamesAFewOfThem() throws {
    XCTAssertNil(PaneModel.leftOutMessage(LeftOutItems()))
    var left = LeftOutItems()
    left.links = (1...7).map { "link\($0)" }
    let text = try XCTUnwrap(PaneModel.leftOutMessage(left))
    XCTAssertTrue(text.contains("(7)") && text.contains("link5") && text.hasSuffix("…"), text)
    XCTAssertFalse(text.contains("link6") || text.contains("devices"), text)
  }

  /// The folder was made for the archive's files; without them there is
  /// nothing the user would want to find, here or in the Trash.
  func testAFailedExtractHereLeavesNoFolder() async throws {
    let source = try harness.dir("bad-src")
    try harness.file("a.txt", in: source, bytes: 5)
    let bad = try harness.zip(source, as: "bad.zip")
    var bytes = try Data(contentsOf: bad)
    // The checksum in the directory: the listing reads, the content does not match it.
    let record = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4B, 1, 2]), options: .backwards))
    bytes[record.lowerBound + 16] ^= 0xFF
    try bytes.write(to: bad)
    let pane = await harness.pane()
    pane.selection = [bad.path]
    pane.extractSelectionHere()
    let failed = await waitUntil { pane.alertMessage != nil && !pane.isMutating }
    XCTAssertTrue(failed)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("bad").path))
    XCTAssertFalse(harness.undo.canUndo)
  }

  /// Opened from the archive and saved by an app (same size): Extract Here
  /// still gives the archive's bytes. It writes straight into its folder,
  /// so the edited copy is neither used nor moved.
  func testExtractHereAfterAnEditGivesTheArchivesContentAndLeavesTheEdit() async throws {
    let pane = await harness.pane()
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "a.txt")
    let opened = try await pane.localURLs(for: [entry], retry: {})
    let local = try XCTUnwrap(opened?.first)
    try Data("EDIT!".utf8).write(to: local)

    pane.selection = [zip.path]
    pane.extractSelectionHere()
    let extracted = harness.root.appendingPathComponent("x/a.txt")
    let done = await waitUntil {
      FileManager.default.fileExists(atPath: extracted.path) && !pane.isMutating
    }
    XCTAssertTrue(done, pane.alertMessage ?? "")
    XCTAssertEqual(try String(contentsOf: extracted, encoding: .utf8), "AAAAA")
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "EDIT!")
    XCTAssertNil(pane.alertMessage)
  }

  func testDroppingAnEntryOutOfAnArchiveCopiesTheExtractedFile() async throws {
    let target = try harness.dir("target")
    let pane = await harness.pane(at: target)
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "notes.md")
    XCTAssertTrue(pane.handleDrop(DroppedItems(urls: [entry], isInternal: true), into: target))
    let landed = await waitUntil {
      FileManager.default.fileExists(atPath: target.appendingPathComponent("notes.md").path)
    }
    XCTAssertTrue(landed, pane.alertMessage ?? "")
    XCTAssertFalse(
      pane.handleDrop(
        DroppedItems(urls: [target.appendingPathComponent("notes.md")], isInternal: true),
        into: ArchiveURL.root(of: zip)), "nothing can be dropped INTO an archive")
  }

  /// The drop is the copy the pointer shows, also within one disk: what is
  /// dragged is the entry's extraction in the temporary folder, and Undo of
  /// a move would put the user's file back there, out of sight.
  func testADroppedEntryIsACopyAndUndoNeverTakesItToTheTemporaryFolder() async throws {
    let target = try harness.dir("target")
    let pane = await harness.pane(at: target)
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "notes.md")
    let landed = target.appendingPathComponent("notes.md")
    func drop() async {
      XCTAssertTrue(pane.handleDrop(DroppedItems(urls: [entry], isInternal: true), into: target))
      let done = await waitUntil {
        FileManager.default.fileExists(atPath: landed.path) && self.harness.undo.canUndo
      }
      XCTAssertTrue(done, pane.alertMessage ?? "")
      XCTAssertEqual(harness.undo.stack.undoTitle, "Copy")
    }
    func trashed() -> [String] {
      ((try? FileManager.default.contentsOfDirectory(atPath: harness.trash.path)) ?? [])
        .filter { $0.hasSuffix(".md") }
    }

    await drop()
    await harness.undo.undo()
    XCTAssertFalse(FileManager.default.fileExists(atPath: landed.path))
    XCTAssertEqual(trashed().count, 1, "Undo of a copy puts the copy in the Trash")

    await drop()
    let handle = try FileHandle(forWritingTo: landed)  // the user works in the file
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(" MY WORK".utf8))
    try handle.close()
    await harness.undo.undo()
    let texts = trashed().compactMap {
      try? String(contentsOf: harness.trash.appendingPathComponent($0), encoding: .utf8)
    }
    XCTAssertEqual(texts.count, 2)
    XCTAssertEqual(
      texts.filter { $0.hasSuffix(" MY WORK") }.count, 1,
      "the file the user worked in is in the Trash, where it can be found")
  }

  func testAliasKeysMakeNothingOfAnEntry() async throws {
    let target = try harness.dir("target")
    let pane = await harness.pane(at: target)
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "notes.md")
    XCTAssertFalse(
      pane.handleDrop(
        DroppedItems(urls: [entry], isInternal: true), into: target,
        keys: InputSnapshot(isCommandDown: true, isOptionDown: true)))
    try await Task.sleep(for: .milliseconds(200))  // proving that nothing happens
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    XCTAssertNil(pane.alertMessage)
    XCTAssertFalse(harness.undo.canUndo)
  }

  func testADropWhoseExtractionFailsSaysSo() async throws {
    let target = try harness.dir("target")
    let pane = await harness.pane(at: target)
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "notes.md")
    // the archive is damaged after the drag began
    try Data(try Data(contentsOf: zip).prefix(100)).write(to: zip)
    XCTAssertTrue(pane.handleDrop(DroppedItems(urls: [entry], isInternal: true), into: target))
    let reported = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(reported, "a failed extraction is reported, never a silent no-op")
    XCTAssertTrue(pane.alertMessage?.hasPrefix("Drop failed") == true, pane.alertMessage ?? "")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: target.appendingPathComponent("notes.md").path))
  }

  func testArchiveEntriesGetIconsWithoutAFileOnDisk() async throws {
    let pane = await paneInsideZip()
    for item in pane.items {
      XCTAssertFalse(item.url.isFileURL)
      XCTAssertGreaterThan(IconProvider.icon(for: item).size.width, 0, item.name)
    }
    XCTAssertGreaterThan(
      IconProvider.icon(for: ArchiveURL.root(of: zip)).size.width, 0,
      "the root shows the archive file's icon")
  }

  func testAPaneCreatedInsideAnArchiveStaysThere() async throws {
    let pane = await harness.pane(at: ArchiveURL.root(of: zip))
    let listed = await waitUntil { !pane.isLoading && !pane.items.isEmpty }
    XCTAssertTrue(listed)
    XCTAssertEqual(
      pane.currentURL, ArchiveURL.root(of: zip),
      "loadError=\(String(describing: pane.loadError)) alert=\(pane.alertMessage ?? "-")")
    XCTAssertTrue(pane.isInsideArchive)
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(
      pane.currentURL, ArchiveURL.root(of: zip), "…and does not drift to the archive's folder later"
    )
    let tab = TabState(pane: pane) { [harness] url in harness!.makePane(at: url) }
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    _ = tab
    let second = window.newTab(startingAt: pane.currentURL)
    XCTAssertEqual(
      second.activePane.currentURL, ArchiveURL.root(of: zip),
      "a new tab at an archive URL opens inside it")
    for tab in window.tabs { tab.retire() }
  }
}

@MainActor
final class ArchiveTreeTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testTreeListsArchivesNextToFoldersAndEntersThem() async throws {
    let src = try harness.dir("src")
    try harness.file("a.txt", in: src)
    try harness.dir("inner", in: src)
    let zip = try harness.zip(src, as: "x.zip")
    let pool = TreeWatcherPool(capacity: 4)
    let root = TreeNode(
      url: harness.root, loader: TreeLoader(registry: harness.providers), pool: pool)
    let children = await root.loadedChildren()
    XCTAssertEqual(
      children.map(\.name), ["src", "x.zip"], "the archive sits among the folders without any click"
    )
    let archiveNode = try XCTUnwrap(children.first { $0.name == "x.zip" })
    XCTAssertEqual(archiveNode.url, ArchiveURL.root(of: zip))
    XCTAssertFalse(archiveNode.isLeaf)
    let inside = await archiveNode.loadedChildren()
    XCTAssertEqual(inside.map(\.name), ["inner"], "expanding the archive node lists its folders")
    let revealed = await root.reveal(ArchiveURL.url(archiveFile: zip, innerPath: "inner"))
    XCTAssertEqual(revealed?.url, ArchiveURL.url(archiveFile: zip, innerPath: "inner"))
    pool.releaseAll()
  }

  func testTheSidebarSettingHidesArchivesAndRefreshesExpandedNodes() async throws {
    let src = try harness.dir("src")
    try harness.dir("inner", in: src)
    _ = try harness.zip(src, as: "x.zip")
    let setting = Flag(true)
    let pool = TreeWatcherPool(capacity: 4)
    let loader = TreeLoader(registry: harness.providers) { setting.value }
    let root = TreeNode(url: harness.root, loader: loader, pool: pool)
    root.isExpanded = true
    _ = await root.loadedChildren()
    XCTAssertEqual(root.children?.map(\.name), ["src", "x.zip"])

    setting.value = false
    root.refreshExpandedSubtree()
    let hidden = await waitUntil { root.children?.map(\.name) == ["src"] }
    XCTAssertTrue(
      hidden,
      "turning the setting off re-lists expanded nodes without the archive: \(root.children?.map(\.name) ?? [])"
    )

    setting.value = true
    root.refreshExpandedSubtree()
    let shown = await waitUntil { root.children?.map(\.name) == ["src", "x.zip"] }
    XCTAssertTrue(shown)
    pool.releaseAll()
  }

  /// Cancelling the caller must reach the detached extraction: a task that is
  /// already cancelled when the work starts extracts nothing.
  func testACancelledExtractionStopsAtOnce() async throws {
    let folder = try harness.dir("many")
    for index in 0..<40 { try harness.file("f\(index).bin", in: folder, bytes: 4_096) }
    let archive = try harness.zip(folder, as: "many.zip")
    let archives = harness.archives
    let extraction = Task { try await archives.materialize([ArchiveURL.root(of: archive)]) }
    extraction.cancel()
    do {
      _ = try await extraction.value
      XCTFail("the cancelled task must not extract")
    } catch is CancellationError {
    }
    // The harness's materializer extracts under <root>/materialized.
    let out = harness.root.appendingPathComponent("materialized")
    let extracted = (FileManager.default.enumerator(atPath: out.path)?.allObjects ?? [])
      .compactMap { $0 as? String }.filter { $0.hasSuffix(".bin") }
    XCTAssertTrue(extracted.isEmpty, "\(extracted)")
  }
}
