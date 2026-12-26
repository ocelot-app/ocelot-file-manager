import XCTest

/// The rows and moments where a command could reach the wrong item: links,
/// archives, equal and unusual names, items gone, locked or in the way, and
/// whatever the pane happens to show.
@MainActor
final class TreeCommandEdgeTests: TreeCommandTestCase {
  // MARK: Links and archives are the item, never what they lead to

  private func linkRows() throws -> [(row: TreeSubject, target: URL)] {
    let links = try harness.dir("links")
    let alias = try FileOperations().createAlias(to: folder, in: links)
    let symlink = links.appendingPathComponent("symlink")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: folder)
    let archive = try harness.zip(folder, as: "links/packed.zip")
    return [
      (try subject(alias), folder), (try subject(symlink), folder), (try subject(archive), archive),
    ]
  }

  func testTheClipboardHoldsTheLinkOrTheArchive() async throws {
    let pane = await paneWithDecoy()
    for (row, _) in try linkRows() {
      pane.cutTreeItem(row)
      XCTAssertTrue(harness.clipboard.isCutActive)
      XCTAssertEqual(harness.clipboard.readFileURLs().map(\.path), [row.item.url.path])
      pane.copy([row.item])
      XCTAssertFalse(harness.clipboard.isCutActive)
      XCTAssertEqual(harness.clipboard.readFileURLs().map(\.path), [row.item.url.path])
    }
  }

  func testRenameAndTrashLeaveTheTargetAlone() async throws {
    let pane = await paneWithDecoy()
    let links = harness.root.appendingPathComponent("links")
    for (index, (row, _)) in try linkRows().enumerated() {
      let new = "renamed-\(index)"
      pane.renameTreeItem(row, to: new)
      await expect { (try? self.names(in: links).contains(new)) == true && !pane.isMutating }
      pane.requestTrash(of: try subject(links.appendingPathComponent(new)))
      await expect { (try? self.names(in: links).contains(new)) == false && !pane.isMutating }
      XCTAssertEqual(try names(in: folder), ["inside.txt"], row.item.name)
    }
    XCTAssertEqual(try names(in: links), [])
    XCTAssertEqual(try names(in: place), ["Work"])
    assertDecoyUntouched(pane)
  }

  func testCompressingALinkLeavesItsTargetAlone() async throws {
    let pane = await paneWithDecoy()
    let links = harness.root.appendingPathComponent("links")
    let rows = try linkRows().prefix(2)
    var count = try names(in: links).count
    for (row, _) in rows {
      count += 1
      pane.compressTreeItem(row)
      await expect { (try? self.names(in: links).count) == count && !pane.isMutating }
      XCTAssertTrue(exists(row.item.url), "the link stays beside its archive")
    }
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
    XCTAssertEqual(try names(in: place), ["Work"])
  }

  func testPasteOnASymbolicLinkLandsInItsTarget() async throws {
    let link = harness.root.appendingPathComponent("symlink")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    harness.clipboard.copy([try harness.file("new.txt", in: home)])
    let pane = await paneWithDecoy()
    pane.paste(intoTreeItem: try subject(link))
    await expect { (try? self.names(in: self.folder)) == ["inside.txt", "new.txt"] }
  }

  // MARK: Names

  func testAFolderOfTheSameNameInThePaneStays() async throws {
    let twin = try harness.dir("Work", in: shown)
    let pane = await harness.pane(at: shown)
    pane.selection = [twin.path]
    pane.requestTrash(of: try subject(folder))
    await expect { !self.exists(self.folder) && !pane.isMutating }
    XCTAssertTrue(exists(twin))
    XCTAssertEqual(pane.selection, [twin.path])
  }

  func testUnusualNamesReachTheRightItem() async throws {
    let unusual = [
      "two  words", "Папка", "composed \u{0439}", "decomposed \u{0438}\u{0306}!", "🗂️ box",
      "reversed \u{202E}gpj", ".hidden",
    ]
    for name in unusual { try harness.dir(name, in: place) }
    let pane = await paneWithDecoy()
    for (index, name) in unusual.enumerated() {
      pane.renameTreeItem(try subject(place.appendingPathComponent(name)), to: "n\(index)")
      let renamed = place.appendingPathComponent("n\(index)")
      await expect { self.exists(renamed) && !pane.isMutating }
      let left = unusual.count - index + 1  // the ones before went to the Trash
      XCTAssertEqual(try names(in: place).count, left, name)
      pane.requestTrash(of: try subject(renamed))
      await expect { !self.exists(renamed) && !pane.isMutating }
    }
    XCTAssertEqual(try names(in: place), ["Work"])
    assertDecoyUntouched(pane)
  }

  func testRenameRefusesWhatIsNoNameAndAllowsAChangeOfCase() async throws {
    let pane = await paneWithDecoy()
    let row = try subject(folder)
    for typed in ["", "   ", "Work", " Work "] { pane.renameTreeItem(row, to: typed) }
    try await Task.sleep(for: .milliseconds(150))  // proving nothing is renamed
    XCTAssertEqual(try names(in: place), ["Work"])
    XCTAssertNil(pane.alertMessage)
    for typed in ["a/b", String(repeating: "x", count: 300)] {
      pane.alertMessage = nil
      pane.renameTreeItem(row, to: typed)
      await expect { pane.alertMessage != nil && !pane.isMutating }
      XCTAssertEqual(try names(in: place), ["Work"])
    }
    pane.renameTreeItem(row, to: "WORK")
    await expect { (try? self.names(in: self.place)) == ["WORK"] }
  }

  // MARK: Gone, locked, without a Trash

  func testAFolderAlreadyGoneIsReportedAndNothingElseChanges() async throws {
    let row = try subject(folder)
    try FileManager.default.removeItem(at: folder)
    let pane = await paneWithDecoy()
    let commands: [(PaneModel) -> Void] = [
      { $0.requestTrash(of: row) }, { $0.renameTreeItem(row, to: "Other") },
      { $0.compressTreeItem(row) },
    ]
    for command in commands {
      pane.alertMessage = nil
      command(pane)
      await expect { pane.alertMessage != nil && !pane.isMutating }
      XCTAssertEqual(try names(in: place), [])
      assertDecoyUntouched(pane)
    }
  }

  func testCancellingEitherQuestionChangesNothing() async throws {
    let pane = await paneWithDecoy(asksBeforeTrash: true)
    let row = try subject(folder)
    pane.requestTrash(of: row)
    XCTAssertEqual(pane.pendingTrash?.map(\.name), ["Work"])
    pane.pendingTrash = nil
    pane.confirmTrash()
    pane.requestPermanentDelete(of: row)
    XCTAssertEqual(pane.pendingPermanentDelete?.map(\.name), ["Work"])
    pane.pendingPermanentDelete = nil
    pane.confirmPermanentDelete()
    try await Task.sleep(for: .milliseconds(150))  // proving nothing goes
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  /// The question of a row was dismissed; the next one is the pane's own.
  func testThePanesQuestionAfterARowsIsAboutThePane() async throws {
    let pane = await paneWithDecoy(asksBeforeTrash: true)
    pane.requestTrash(of: try subject(folder))
    pane.pendingTrash = nil
    pane.requestTrash()
    pane.confirmTrash()
    await expect { !self.exists(self.decoy) && !pane.isMutating }
    XCTAssertTrue(exists(folder))
  }

  func testWithoutATrashItAsksBeforeDeleting() async throws {
    FileOperations.trashLocation = .folderRefusing(harness.trash, refused: [folder.path])
    let pane = await paneWithDecoy()
    pane.requestTrash(of: try subject(folder))
    await expect { pane.pendingPermanentDelete?.map(\.name) == ["Work"] && !pane.isMutating }
    XCTAssertTrue(exists(folder), "never deleted without an answer")
    pane.confirmPermanentDelete()
    await expect { !self.exists(self.folder) && !pane.isMutating }
    assertDecoyUntouched(pane)
  }

  func testALockedFolderAsksAndUndoLocksItAgain() async throws {
    let service = PermissionService()
    _ = try service.apply(.flag(.locked, on: true), to: folder)
    defer { lchflags(folder.path, 0) }
    let pane = await paneWithDecoy()
    pane.requestTrash(of: try subject(folder))
    await expect { pane.lockedItemsPrompt != nil }
    pane.lockedItemsPrompt?.decide(.cancel)
    pane.lockedItemsPrompt = nil
    try await Task.sleep(for: .milliseconds(150))  // proving it stays
    XCTAssertTrue(try service.read(folder).isLocked)

    pane.requestTrash(of: try subject(folder))
    await expect { pane.lockedItemsPrompt != nil }
    pane.lockedItemsPrompt?.decide(.unlockAndContinue)
    pane.lockedItemsPrompt = nil
    await expect { !self.exists(self.folder) && !pane.isMutating }
    await harness.undo.undo()
    XCTAssertTrue(try service.read(folder).isLocked)
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  // MARK: Paste

  private func pasteOverAClash(_ resolution: Resolution) async throws -> [String] {
    let source = try harness.file("inside.txt", in: home, bytes: 9)
    harness.clipboard.copy([source])
    let pane = await paneWithDecoy()
    pane.paste(intoTreeItem: try subject(folder))
    await expect { self.harness.operations.pending != nil }
    let pending = try XCTUnwrap(harness.operations.pending)
    let answers = Dictionary(
      uniqueKeysWithValues: pending.plan.conflicts.map { ($0.id, resolution) })
    pending.decide(.proceed(resolutions: answers, mergePolicy: .skip))
    harness.operations.pending = nil
    await expect { !self.harness.operations.isRunning && !pane.isMutating }
    assertDecoyUntouched(pane)
    return try names(in: folder)
  }

  private func size(of url: URL) throws -> Int {
    try Data(contentsOf: url).count
  }

  func testSkipKeepsWhatIsThere() async throws {
    let left = try await pasteOverAClash(.skip)
    XCTAssertEqual(left, ["inside.txt"])
    XCTAssertEqual(try size(of: folder.appendingPathComponent("inside.txt")), 1)
  }

  func testKeepBothKeepsBoth() async throws {
    let left = try await pasteOverAClash(.keepBoth)
    XCTAssertEqual(left, ["inside 2.txt", "inside.txt"])
    XCTAssertEqual(try size(of: folder.appendingPathComponent("inside.txt")), 1)
  }

  func testReplacePutsTheOldOneInTheTrash() async throws {
    let left = try await pasteOverAClash(.replace)
    XCTAssertEqual(left, ["inside.txt"])
    XCTAssertEqual(try size(of: folder.appendingPathComponent("inside.txt")), 9)
    XCTAssertEqual(try names(in: harness.trash), ["inside.txt"])
  }

  func testAFolderIsNotPastedIntoAFolderInsideIt() async throws {
    let inner = try harness.dir("inner", in: folder)
    let pane = await paneWithDecoy()
    pane.cutTreeItem(try subject(folder))
    pane.paste(intoTreeItem: try subject(inner))
    try await Task.sleep(for: .milliseconds(300))  // proving nothing moves
    harness.operations.pending?.decide(.proceed(resolutions: [:], mergePolicy: .skip))
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(try names(in: place), ["Work"])
    XCTAssertEqual(try names(in: folder), ["inner", "inside.txt"])
    XCTAssertEqual(try names(in: inner), [])
  }

  func testAFolderPastedWhereItIsStaysAsItWas() async throws {
    let pane = await paneWithDecoy()
    pane.cutTreeItem(try subject(folder))
    pane.paste(intoTreeItem: try subject(place))
    try await Task.sleep(for: .milliseconds(300))  // proving nothing is moved or doubled
    harness.operations.pending?.decide(.cancel)
    XCTAssertEqual(try names(in: place), ["Work"])
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  func testOneUndoReturnsAFileCutInThePane() async throws {
    let pane = await paneWithDecoy()
    harness.clipboard.cut([decoy])
    pane.paste(intoTreeItem: try subject(folder))
    await expect {
      !self.exists(self.decoy) && !pane.isMutating && !self.harness.operations.isRunning
    }
    XCTAssertFalse(harness.clipboard.isCutActive)
    await harness.undo.undo()
    XCTAssertTrue(exists(decoy))
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  // MARK: Whatever the pane shows

  /// Rename, Paste and Trash of the row, with the pane in `state`.
  private func checkCommands(
    in pane: PaneModel, _ state: String, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let before = (url: pane.currentURL, selection: pane.selection, search: pane.searchText)
    let subjectFolder = try harness.dir("Subject", in: place)
    let source = try harness.file("pasted.txt", in: home)
    pane.renameTreeItem(try subject(subjectFolder), to: "Renamed")
    let renamed = place.appendingPathComponent("Renamed")
    await expect(file: file, line: line) { self.exists(renamed) && !pane.isMutating }
    harness.clipboard.copy([source])
    pane.paste(intoTreeItem: try subject(renamed))
    let pasted = renamed.appendingPathComponent("pasted.txt")
    await expect(file: file, line: line) {
      self.exists(pasted) && !self.harness.operations.isRunning && !pane.isMutating
    }
    pane.requestTrash(of: try subject(renamed))
    await expect(file: file, line: line) { !self.exists(renamed) && !pane.isMutating }
    XCTAssertTrue(exists(decoy), state, file: file, line: line)
    XCTAssertEqual(try names(in: folder), ["inside.txt"], state, file: file, line: line)
    XCTAssertEqual(pane.currentURL, before.url, state, file: file, line: line)
    XCTAssertEqual(pane.selection, before.selection, state, file: file, line: line)
    XCTAssertEqual(pane.searchText, before.search, state, file: file, line: line)
    XCTAssertNil(pane.alertMessage, state, file: file, line: line)
  }

  func testCommandsWithAnySelection() async throws {
    let more = [try harness.file("2.txt", in: shown), try harness.file("3.txt", in: shown)]
    let pane = await harness.pane(at: shown)
    try await checkCommands(in: pane, "nothing selected")
    pane.selection = Set((more + [decoy]).map(\.path))
    try await checkCommands(in: pane, "three selected")
    let listing = await harness.pane(at: place)
    listing.selection = [folder.path]
    try await checkCommands(in: listing, "the row's folder is on screen")
  }

  func testCommandsWithSearchResultsOnScreen() async throws {
    let pane = await harness.pane(at: shown)
    pane.searchText = "decoy"
    await expect { !pane.isSearchRunning && pane.searchResults.map(\.name) == ["decoy.txt"] }
    pane.selection = [decoy.path]
    try await checkCommands(in: pane, "flat results")
    pane.resultGrouping = .folder
    try await checkCommands(in: pane, "grouped results")
  }

  func testCommandsWithAnArchiveOnScreen() async throws {
    let archive = try harness.zip(folder, as: "outside.zip")
    let pane = await harness.pane(at: shown)
    pane.navigate(to: PaneModel.enterURL(for: try subject(archive).item))
    await expect { pane.items.map(\.name) == ["inside.txt"] }
    pane.selection = Set(pane.items.map(\.id))
    try await checkCommands(in: pane, "inside an archive")
  }
}
