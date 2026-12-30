import XCTest

@MainActor
final class PaneModelTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testListingIsSortedFoldersFirstAndSelectionSurvivesReloadByPath() async throws {
    try harness.file("b.txt")
    try harness.file("a.txt")
    let sub = try harness.dir("sub")
    let pane = await harness.pane()
    XCTAssertEqual(pane.items.map(\.name), ["sub", "a.txt", "b.txt"])
    pane.selection = [sub.path]
    try harness.file("c.txt")
    await pane.reloadAndWait()
    XCTAssertEqual(
      pane.selection, [sub.path],
      "selection is kept by path across reloads; ids=\(pane.items.map(\.id))")
    try FileManager.default.removeItem(at: sub)
    await pane.reloadAndWait()
    XCTAssertTrue(pane.selection.isEmpty, "a vanished item leaves the selection")
  }

  func testBackWhileSearchingShowsTheOldFolderNotTheOldResults() async throws {
    let sub = try harness.dir("sub")
    try harness.file("hit.txt", in: sub)
    try harness.file("other.md")
    let pane = await harness.pane()
    pane.navigate(to: sub)
    await pane.reloadAndWait()
    pane.searchText = "hit"
    let ok = await waitUntil { !pane.isSearchRunning && pane.items.map(\.name) == ["hit.txt"] }
    XCTAssertTrue(ok, "search finds the file")

    pane.goBack()
    await pane.reloadAndWait()
    XCTAssertFalse(pane.showsSearchResults, "Back ends the search")
    XCTAssertEqual(pane.currentURL, harness.root.standardizedFileURL)
    XCTAssertEqual(
      pane.items.map(\.name), ["sub", "other.md"],
      "the listing is the old folder's, not the old results")
    XCTAssertTrue(pane.canGoForward)
  }

  func testRetireStopsASearchAndItsLateEventsNeverLand() async throws {
    let deep = try harness.dir("deep")
    for index in 0..<300 {
      try harness.file("f\(index).txt", in: try harness.dir("d\(index)", in: deep))
    }
    let pane = await harness.pane(at: deep)
    pane.searchText = "f"
    let ok = await waitUntil { pane.isSearchRunning }
    XCTAssertTrue(ok, "the search starts after the debounce")
    pane.retire()
    XCTAssertFalse(pane.isSearchRunning)
    XCTAssertNil(pane.searchTask)
    let before = pane.itemsVersion
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(
      pane.itemsVersion, before, "no result batch of the cancelled walk reaches the pane")
  }

  func testASecondMutationWhileOneRunsIsRefusedWithAMessage() async throws {
    let pane = await harness.pane()
    let firstMayEnd = TestGate()
    let slow = Task { await pane.performMutation(title: "Slow") { await firstMayEnd.wait() } }
    let started = await waitUntil { pane.isMutating }
    XCTAssertTrue(started)
    await pane.performMutation(title: "Second") {
      XCTFail("must not run while the first is running")
    }
    XCTAssertTrue(
      pane.alertMessage?.contains("Second") ?? false,
      "the user is told, nothing is dropped silently")
    firstMayEnd.release()
    await slow.value
    XCTAssertFalse(pane.isMutating)
  }

  func testDropOfAFolderIntoItselfBeepsAndMovesNothing() async throws {
    let folder = try harness.dir("folder")
    try harness.file("x.txt", in: folder)
    let pane = await harness.pane()
    XCTAssertTrue(pane.handleDrop(DroppedItems(urls: [folder], isInternal: true), into: folder))
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertFalse(harness.operations.isRunning)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder.path), ["x.txt"],
      "nothing was copied inside")
  }

  func testInternalDropOnTheSameVolumeMovesAndSelectsWhatLanded() async throws {
    let file = try harness.file("move.txt")
    let target = try harness.dir("target")
    let pane = await harness.pane(at: target)
    XCTAssertTrue(pane.handleDrop(DroppedItems(urls: [file], isInternal: true), into: target))
    let ok = await waitUntil {
      FileManager.default.fileExists(atPath: target.appendingPathComponent("move.txt").path)
    }
    XCTAssertTrue(ok)
    let selected = await waitUntil {
      pane.selection == [target.appendingPathComponent("move.txt").standardizedFileURL.path]
    }
    XCTAssertTrue(selected)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: file.path), "internal + same volume = move")
    XCTAssertTrue(harness.undo.canUndo)
  }

  func testOptionHeldAtTheDropCopiesWithinOneVolume() async throws {
    let file = try harness.file("copy.txt")
    let target = try harness.dir("target")
    let pane = await harness.pane(at: target)
    XCTAssertTrue(
      pane.handleDrop(
        DroppedItems(urls: [file], isInternal: true), into: target,
        keys: InputSnapshot(isOptionDown: true)))
    let landed = await waitUntil {
      FileManager.default.fileExists(atPath: target.appendingPathComponent("copy.txt").path)
        && !self.harness.operations.isRunning
    }
    XCTAssertTrue(landed)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the original stays")
  }

  func testDeletedFolderRelocatesToTheNearestAncestorWithAnExplanation() async throws {
    let sub = try harness.dir("sub")
    let pane = await harness.pane(at: sub)
    try FileManager.default.removeItem(at: sub)
    let ok = await waitUntil {
      pane.currentURL == self.harness.root.standardizedFileURL
    }
    XCTAssertTrue(ok, "the watcher reports the loss and the pane moves up")
    XCTAssertTrue(pane.alertMessage?.contains("no longer available") ?? false)
    XCTAssertNil(pane.loadError)
  }

  func testARenamedAncestorIsFollowedByInodeWhenTheReferencesAreBuiltOffTheMainActor() async throws
  {
    let parent = try harness.dir("parent")
    let child = try harness.dir("child", in: parent)
    let pane = await harness.pane(at: child)
    let built = await pane.references?.value ?? []
    XCTAssertGreaterThanOrEqual(built.count, 2, "the folder and its ancestors have inode handles")
    // The ancestors' watchers are made with the folder's own, so once the
    // folder's reports a change, theirs are live too.
    let armed = try await armWatch(in: child) {
      pane.items.contains { $0.name.hasPrefix("arming-") }
    }
    XCTAssertTrue(armed, "the pane's watcher never reported a change")
    let renamed = harness.root.appendingPathComponent("renamed parent", isDirectory: true)
    try FileManager.default.moveItem(at: parent, to: renamed)
    let followed = await waitUntil {
      pane.currentURL == renamed.appendingPathComponent("child").standardizedFileURL
    }
    XCTAssertTrue(followed, "\(pane.currentURL.path)")
    XCTAssertNil(pane.loadError)
  }

  func testGoUpReselectsTheFolderWeCameFrom() async throws {
    let sub = try harness.dir("sub")
    let pane = await harness.pane(at: sub)
    pane.goUp()
    await pane.reloadAndWait()
    XCTAssertEqual(pane.currentURL, harness.root.standardizedFileURL)
    XCTAssertEqual(pane.selection, [sub.standardizedFileURL.path])
  }

  func testHiddenFilesAreListedOnlyWhenRequested() async throws {
    try harness.file(".secret")
    try harness.file("plain")
    let pane = await harness.pane()
    pane.includeHidden = false
    await pane.reloadAndWait()
    XCTAssertEqual(pane.items.map(\.name), ["plain"])
    pane.includeHidden = true
    await pane.reloadAndWait()
    XCTAssertEqual(pane.items.map(\.name), [".secret", "plain"])
  }

  func testSlowSecondClickOnTheNameRenamesButADoubleClickOpensInstead() async throws {
    let sub = try harness.dir("sub")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.items.first { $0.name == "sub" })
    pane.selection = [item.id]
    pane.armSlowClickRename(of: item)
    let renaming = await waitUntil { pane.renamingID == item.id }
    XCTAssertTrue(renaming, "a slow second click on the name starts the rename")
    pane.cancelRename()

    pane.armSlowClickRename(of: item)
    pane.cellDoubleClicked(item)  // the second click arrived in time → open, not rename
    let opened = await waitUntil { pane.currentURL == sub.standardizedFileURL }
    XCTAssertTrue(opened)
    // Proving the rename does NOT start: past the interval, with room to spare.
    try await Task.sleep(for: .seconds(PaneHarness.slowClickInterval + 0.2))
    XCTAssertNil(pane.renamingID, "the armed rename was cancelled by the double-click")
  }

  // MARK: Rename needs a name field

  func testRenameNeedsANameFieldAndLeavingTheViewOrFolderDropsOneInProgress() async throws {
    let sub = try harness.dir("sub")
    try harness.file("a.txt")
    let pane = await harness.pane()
    let file = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })
    pane.selection = [file.id]

    pane.setViewMode(.gallery)
    pane.beginRename()
    XCTAssertEqual(pane.renamingID, file.id, "the gallery's strip has a name field")
    pane.setViewMode(.list)
    XCTAssertNil(pane.renamingID, "switching views drops the rename together with its field")

    pane.selection = [file.id]
    pane.beginRename()
    XCTAssertEqual(pane.renamingID, file.id)
    pane.setViewMode(.gridMedium)
    XCTAssertNil(pane.renamingID, "switching views drops the rename together with its field")

    pane.setViewMode(.list)
    pane.selection = [file.id]
    pane.beginRename()
    pane.navigate(to: sub)
    XCTAssertNil(pane.renamingID, "the old folder's row is gone")
    XCTAssertFalse(pane.isEditingText, "Delete, Return and the arrows work again")
  }

  func testEscapeThatReachesThePaneEndsARenameWhoseFieldLostTheKeyboard() async throws {
    let folder = try harness.dir("International")
    let pane = await harness.pane()
    pane.setViewMode(.gridMedium)
    pane.selection = [folder.path]
    pane.beginRename()
    XCTAssertEqual(pane.renamingID, folder.path)

    let handled = pane.handle(.escape, command: false, shift: false, registry: CommandRegistry())
    XCTAssertTrue(handled, "the pane takes Escape while a rename is open")
    XCTAssertNil(pane.renamingID, "Escape ends the rename even without a focused field")
    XCTAssertEqual(pane.selection, [folder.path], "only the rename ends, not the selection")
    XCTAssertFalse(pane.isEditingText, "Delete, Return and the arrows work again")
  }

  func testGroupedSearchResultsRefuseRenameAndAnArmedSlowClickDiesWithTheViewSwitch() async throws {
    try harness.file("hit.txt")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.items.first)
    pane.selection = [item.id]
    pane.armSlowClickRename(of: item)
    pane.setViewMode(.gallery)  // ⌘5 inside the double-click interval
    // Proving the rename does NOT start: past the interval, with room to spare.
    try await Task.sleep(for: .seconds(PaneHarness.slowClickInterval + 0.2))
    XCTAssertNil(pane.renamingID, "the view switch cancels an armed rename")

    pane.setViewMode(.list)
    pane.resultGrouping = .folder
    pane.searchText = "hit"
    let found = await waitUntil { !pane.isSearchRunning && pane.searchResults.count == 1 }
    XCTAssertTrue(found)
    pane.selection = [item.id]
    pane.beginRename()
    XCTAssertNil(pane.renamingID, "grouped results are a SwiftUI list without a name field")
  }

  // MARK: Open in New Tab from search results

  func testOpenInNewTabFromSearchResultsShowsEachResultSelectedInItsFolder() async throws {
    let sub = try harness.dir("sub")
    try harness.file("hit-top.txt")
    try harness.file("hit-1.txt", in: sub)
    try harness.file("hit-2.txt", in: sub)
    try harness.file("other.txt", in: sub)
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    let pane = window.activePane
    await pane.reloadAndWait()
    pane.searchText = "hit"
    let found = await waitUntil {
      !pane.isSearchRunning && pane.searchResults.count == 3 && pane.items.count == 3
        && pane.items.allSatisfy { $0.name.hasPrefix("hit") }
    }
    XCTAssertTrue(found, "search finds the three hits")
    pane.selectAll()
    let expected = Dictionary(grouping: pane.items) {
      $0.url.deletingLastPathComponent().standardizedFileURL
    }
    .mapValues { Set($0.map(\.id)) }
    XCTAssertTrue(
      pane.canOpenElsewhere(pane.selectedItems), "files in search results open their folders")

    pane.openSelectionInNewTabs()
    XCTAssertEqual(window.tabs.count, 3, "one tab per folder, not per file")
    let opened = window.tabs.dropFirst().map(\.activePane)
    XCTAssertEqual(Set(opened.map(\.currentURL)), Set(expected.keys))
    let selected = await waitUntil { opened.allSatisfy { $0.selection == expected[$0.currentURL] } }
    XCTAssertTrue(selected, "each tab selects exactly the results that live in its folder")
    XCTAssertTrue(pane.showsSearchResults, "the results stay in their tab")
  }

  func testOpeningSearchResultsElsewhereIsCappedAndPlainFilesNeedASearch() async throws {
    for index in 0...PaneModel.maxEnclosingFoldersToOpen {
      try harness.file("hit.txt", in: try harness.dir("d\(index)"))
    }
    let pane = await harness.pane()
    pane.selection = [try XCTUnwrap(pane.items.first { $0.name == "d0" }).id]
    XCTAssertTrue(
      pane.canOpenElsewhere(pane.selectedItems), "a folder in a plain listing opens itself")

    pane.searchText = "hit"
    let found = await waitUntil {
      !pane.isSearchRunning && pane.searchResults.count == PaneModel.maxEnclosingFoldersToOpen + 1
        && pane.items.allSatisfy { $0.name == "hit.txt" }
    }
    XCTAssertTrue(found)
    pane.selectAll()
    XCTAssertFalse(
      pane.canOpenElsewhere(pane.selectedItems),
      "⌘A over results in 11 folders must not open 11 tabs")
    pane.selection = Set(pane.items.prefix(PaneModel.maxEnclosingFoldersToOpen).map(\.id))
    XCTAssertTrue(pane.canOpenElsewhere(pane.selectedItems))

    pane.clearSearch()
    await pane.reloadAndWait()
    try harness.file("plain.txt")
    await pane.reloadAndWait()
    pane.selection = [try XCTUnwrap(pane.items.first { $0.name == "plain.txt" }).id]
    XCTAssertFalse(
      pane.canOpenElsewhere(pane.selectedItems), "outside a search a file has no tab to open")
  }

  /// New Folder selects the folder and opens its name field in every view
  /// that has one: the list, the icons and the gallery's strip.
  func testANewFolderIsSelectedAndRenamedInline() async throws {
    let pane = await harness.pane()
    for mode in [ViewMode.list, .gridMedium, .gallery] {
      pane.viewMode = mode
      pane.createNewFolder()
      let renaming = await waitUntil { !pane.isMutating && pane.renamingID != nil }
      XCTAssertTrue(renaming, "\(mode): the rename starts")
      XCTAssertEqual(pane.renamingID, pane.selection.first, "\(mode)")
      pane.cancelRename()
    }
    XCTAssertEqual(pane.items.filter { $0.isDirectory }.count, 3)
  }

  /// A file whose tags cannot be read keeps them: it is skipped and named,
  /// while the others get the tag.
  func testATagToggleSkipsAndReportsAFileItCannotRead() async throws {
    let kept = try harness.file("kept.txt")
    let pane = await harness.pane()
    let ghost = FileItem(
      url: harness.root.appendingPathComponent("ghost.txt"), name: "ghost.txt", isDirectory: false)
    pane.toggleTag("Red", on: [try XCTUnwrap(pane.item(withID: kept.path)), ghost])
    let reported = await waitUntil {
      pane.alertMessage?.contains("ghost.txt") ?? false
    }
    XCTAssertTrue(reported, "\(pane.alertMessage ?? "nil")")
    XCTAssertEqual(try TagService.read(kept), ["Red"], "the readable file still got its tag")
    XCTAssertThrowsError(try TagService.read(ghost.url))
  }

  /// The gallery's keys stay with it only while no other AppKit view holds
  /// the keyboard (the sidebar's outline, another list, a text field).
  func testTheGalleryLeavesKeysToOtherFocusedViews() {
    XCTAssertTrue(GalleryView.keyboardIsElsewhere(NSOutlineView()))
    XCTAssertTrue(GalleryView.keyboardIsElsewhere(NSTextView()))
    XCTAssertFalse(GalleryView.keyboardIsElsewhere(NSView()))
    XCTAssertFalse(GalleryView.keyboardIsElsewhere(nil))
  }

  /// A name with a reversing character is drawn in its real order with a
  /// marker; the rename field still edits the real name.
  func testTheListDrawsAMarkerInsteadOfTheReversingCharacter() async throws {
    let spoof = "photo\u{202E}gpj.app"
    let drawn = NameCellView.markedName(spoof, fontSize: 13).string
    XCTAssertFalse(drawn.unicodeScalars.contains("\u{202E}"))
    XCTAssertTrue(drawn.hasPrefix("photo RLO gpj.app"), drawn)
  }

  func testAMissingTargetIsToldApartFromAnUnreadableOne() {
    XCTAssertTrue(PaneModel.isMissing(CocoaError(.fileReadNoSuchFile)))
    XCTAssertTrue(PaneModel.isMissing(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
    XCTAssertFalse(PaneModel.isMissing(CocoaError(.fileReadNoPermission)))
  }

  /// A folder sorted by a plugin column keeps that order through a reload.
  func testAReloadKeepsThePluginColumnsOrder() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    let column = ColumnID("p/c")
    pane.pluginColumnValues[column] = [a.path: .text("2"), b.path: .text("1")]
    pane.pluginSort = (column, true)
    await pane.reloadAndWait()
    XCTAssertEqual(pane.items.map(\.name), ["b.txt", "a.txt"], "by the column, not by name")
  }

  func testMissingNoticesSayTheyCouldNotBeLoaded() async {
    // The test bundle carries no ACKNOWLEDGEMENTS.md: the page says so.
    let text = await AcknowledgementsView.load()
    XCTAssertEqual(text, AcknowledgementsView.unavailable, "never a blank page")
  }

  // MARK: Edges

  func testAnUnreadableFolderShowsNoPermission() async throws {
    let locked = try harness.dir("locked")
    try harness.file("inside.txt", in: locked)
    chmod(locked.path, 0)
    defer { chmod(locked.path, 0o755) }
    let pane = await harness.pane(at: locked)
    XCTAssertEqual(
      pane.loadError, .noPermission("No permission to access this folder."),
      "the folder's own permissions, which System Settings do not change")
    XCTAssertTrue(pane.items.isEmpty)
  }

  /// A rename onto a name that is taken is refused and said; nothing is overwritten.
  func testARenameOntoATakenNameChangesNothing() async throws {
    let a = try harness.file("a.txt", bytes: 1)
    let b = try harness.file("b.txt", bytes: 2)
    let pane = await harness.pane()
    pane.selection = [a.path]
    pane.beginRename()
    XCTAssertEqual(pane.renamingID, a.path)
    pane.commitRename("b.txt")
    let reported = await waitUntil { pane.alertMessage != nil && !pane.isMutating }
    XCTAssertTrue(reported)
    XCTAssertEqual(try Data(contentsOf: b).count, 2, "the other file is untouched")
    XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
  }

  /// A name confirmed while another operation runs in the pane is refused,
  /// and the message says the rename did not happen (it does not wait).
  func testARenameWhileThePaneIsBusySaysItDidNotStart() async throws {
    let a = try harness.file("a.txt", bytes: 1)
    let pane = await harness.pane()
    pane.selection = [a.path]
    pane.beginRename()
    pane.isMutating = true  // a compress started while the field was open
    pane.commitRename("b.txt")
    let reported = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(reported)
    XCTAssertTrue(
      pane.alertMessage?.contains("did not start") ?? false, "\(pane.alertMessage ?? "")")
    XCTAssertTrue(FileManager.default.fileExists(atPath: a.path), "the name is unchanged")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("b.txt").path))
    pane.isMutating = false
  }

  /// A pane closed while its mutation still runs: the mutation ends, the
  /// pane is no longer mutating, and it lists nothing more.
  func testAPaneRetiredDuringAMutationEndsQuietly() async throws {
    let pane = await harness.pane()
    let mutationMayEnd = TestGate()
    let running = Task { await pane.performMutation(title: "Hold") { await mutationMayEnd.wait() } }
    let started = await waitUntil { pane.isMutating }
    XCTAssertTrue(started)
    pane.retire()
    mutationMayEnd.release()
    await running.value
    XCTAssertFalse(pane.isMutating)
    XCTAssertNil(pane.alertMessage)
    let generation = pane.loadGeneration
    pane.reload()
    XCTAssertEqual(pane.loadGeneration, generation, "a retired pane starts no load")
    XCTAssertTrue(pane.isRetired, "a retired pane stays retired")
  }
}
