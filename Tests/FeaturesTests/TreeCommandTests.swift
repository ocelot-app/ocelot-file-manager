import XCTest

/// Commands from a sidebar row act on the row's item. A decoy is selected in
/// the pane throughout: it must come out untouched and still selected.
@MainActor
final class TreeCommandTests: TreeCommandTestCase {
  // MARK: Trash and deletion

  func testTrashTakesTheRowAndUndoBringsItBack() async throws {
    let pane = await paneWithDecoy()
    pane.requestTrash(of: try subject(folder))
    await expect { !self.exists(self.folder) && !pane.isMutating }
    assertDecoyUntouched(pane)
    await harness.undo.undo()
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
    assertDecoyUntouched(pane)
  }

  func testTheTrashQuestionIsAboutTheRowWhateverIsSelectedLater() async throws {
    let pane = await paneWithDecoy(asksBeforeTrash: true)
    pane.selection = []
    pane.requestTrash(of: try subject(folder))
    XCTAssertEqual(pane.pendingTrash?.map(\.name), ["Work"])
    XCTAssertTrue(exists(folder), "nothing goes before the answer")
    pane.selection = [decoy.path]
    pane.confirmTrash()
    await expect { !self.exists(self.folder) && !pane.isMutating }
    assertDecoyUntouched(pane)
  }

  func testDeletePermanentlyAsksAndTakesTheRowAlone() async throws {
    let pane = await paneWithDecoy()
    pane.requestPermanentDelete(of: try subject(folder))
    XCTAssertEqual(pane.pendingPermanentDelete?.map(\.name), ["Work"])
    XCTAssertTrue(exists(folder))
    pane.confirmPermanentDelete()
    await expect { !self.exists(self.folder) && !pane.isMutating }
    assertDecoyUntouched(pane)
  }

  /// The question names an item; another one that took its place is not it.
  func testDeletePermanentlyRefusesAnotherItemOfThatName() async throws {
    let pane = await paneWithDecoy()
    pane.requestPermanentDelete(of: try subject(folder))
    _ = await pane.pendingDeleteCheck?.value
    try FileManager.default.moveItem(at: folder, to: place.appendingPathComponent("Moved"))
    try harness.dir("Work", in: place)
    pane.confirmPermanentDelete()
    await expect { pane.alertMessage != nil }
    XCTAssertEqual(try names(in: place), ["Moved", "Work"])
  }

  func testTheTrashAnswerIsAboutTheItemTheQuestionShowed() async throws {
    let pane = await paneWithDecoy(asksBeforeTrash: true)
    pane.requestTrash(of: try subject(folder))
    _ = await pane.pendingDeleteCheck?.value
    try FileManager.default.moveItem(at: folder, to: place.appendingPathComponent("Moved"))
    try harness.dir("Work", in: place)
    pane.confirmTrash()
    await expect { pane.alertMessage != nil }
    XCTAssertEqual(try names(in: place), ["Moved", "Work"])
  }

  func testAnAliasIsTrashedAndItsOriginalStays() async throws {
    let alias = try FileOperations().createAlias(to: folder, in: try harness.dir("links"))
    let row = try subject(alias)
    XCTAssertEqual(row.entry.lastPathComponent, "Work", "entering it leads to the original")
    let pane = await paneWithDecoy()
    pane.requestTrash(of: row)
    await expect { !self.exists(alias) && !pane.isMutating }
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  func testProtectedFoldersBookmarksAndRootsNeverGo() async throws {
    let documents = try harness.dir("Documents", in: home)
    let pane = await paneWithDecoy()
    let rows = [
      try subject(documents), try subject(folder, role: .bookmark),
      try subject(folder, role: .system),
    ]
    for row in rows {
      pane.requestTrash(of: row)
      pane.requestPermanentDelete(of: row)
      pane.cutTreeItem(row)
      pane.renameTreeItem(row, to: "Other")
      XCTAssertNil(pane.pendingPermanentDelete)
    }
    try await Task.sleep(for: .milliseconds(100))  // proving nothing happens
    XCTAssertTrue(exists(documents))
    XCTAssertTrue(exists(folder))
    XCTAssertFalse(harness.clipboard.hasFileURLs)
  }

  // MARK: Clipboard

  func testCutTakesTheRowAlone() async throws {
    let pane = await paneWithDecoy()
    pane.cutTreeItem(try subject(folder))
    XCTAssertTrue(harness.clipboard.isCutActive)
    XCTAssertEqual(harness.clipboard.readFileURLs().map(\.lastPathComponent), ["Work"])
    XCTAssertTrue(exists(folder), "nothing moves before Paste")
  }

  func testPasteLandsInTheRowsFolder() async throws {
    let source = try harness.file("new.txt", in: home)
    let pane = await paneWithDecoy()
    harness.clipboard.cut([source])
    pane.paste(intoTreeItem: try subject(folder))
    await expect { !self.exists(source) }
    await expect { !self.harness.clipboard.isCutActive }
    XCTAssertEqual(try names(in: folder), ["inside.txt", "new.txt"])
    XCTAssertEqual(try names(in: shown), ["decoy.txt"])
    assertDecoyUntouched(pane)
  }

  func testPasteOnAnAliasLandsInTheOriginal() async throws {
    let alias = try FileOperations().createAlias(to: folder, in: try harness.dir("links"))
    let source = try harness.file("new.txt", in: home)
    let pane = await paneWithDecoy()
    harness.clipboard.copy([source])
    pane.paste(intoTreeItem: try subject(alias))
    await expect { (try? self.names(in: self.folder).count) == 2 }
    XCTAssertTrue(exists(source))
  }

  func testAFolderIsNotPastedIntoItself() async throws {
    let pane = await paneWithDecoy()
    let row = try subject(folder)
    pane.cutTreeItem(row)
    pane.paste(intoTreeItem: row)
    try await Task.sleep(for: .milliseconds(300))  // proving nothing moves
    XCTAssertEqual(try names(in: place), ["Work"])
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  // MARK: Rename, Compress, Make Alias

  func testRenameChangesTheRowAndUndoesIt() async throws {
    let pane = await paneWithDecoy()
    pane.renameTreeItem(try subject(folder), to: "Projects")
    await expect { (try? self.names(in: self.place)) == ["Projects"] && !pane.isMutating }
    assertDecoyUntouched(pane)
    await harness.undo.undo()
    XCTAssertEqual(try names(in: place), ["Work"])
  }

  func testRenameToATakenNameChangesNothing() async throws {
    try harness.dir("Taken", in: place)
    let pane = await paneWithDecoy()
    pane.renameTreeItem(try subject(folder), to: "Taken")
    await expect { pane.alertMessage != nil }
    XCTAssertEqual(try names(in: place), ["Taken", "Work"])
    XCTAssertEqual(try names(in: folder), ["inside.txt"])
  }

  func testCompressAndMakeAliasPutTheResultBesideTheRow() async throws {
    let pane = await paneWithDecoy()
    pane.compressTreeItem(try subject(folder))
    await expect { (try? self.names(in: self.place).count) == 2 && !pane.isMutating }
    pane.makeAliasOfTreeItem(try subject(folder))
    await expect { (try? self.names(in: self.place).count) == 3 && !pane.isMutating }
    XCTAssertEqual(try names(in: shown), ["decoy.txt"])
    assertDecoyUntouched(pane)
  }

  // MARK: Saying what was made

  private func windowWithDecoy() async -> WindowState {
    let window = WindowState(startURL: shown) { [harness] url in harness!.makePane(at: url) }
    await window.activePane.reloadAndWait()
    window.activePane.selection = [decoy.path]
    return window
  }

  func testANoticeSaysWhereTheResultIsAndShowOpensIt() async throws {
    let window = await windowWithDecoy()
    let pane = window.activePane
    pane.compressTreeItem(try subject(folder))
    await expect { window.notices.shownText(.info) != nil }
    let text = window.notices.shownText(.info) ?? ""
    XCTAssertTrue(text.contains("Work.zip") && text.contains("place"), text)
    guard case .made(let record)? = window.notices.stacks.first?.shown.content else {
      return XCTFail("no notice about a made item")
    }
    window.showMade(record)
    await expect { pane.selection == [record.url.path] }
    XCTAssertEqual(pane.currentURL.lastPathComponent, "place")
    XCTAssertTrue(window.notices.isEmpty)
  }

  func testTheNoticeLeavesByItselfAndOthersStay() async throws {
    let window = await windowWithDecoy()
    window.madeNoticeDuration = .milliseconds(50)
    window.post("Stays", level: .warning)
    window.activePane.makeAliasOfTreeItem(try subject(folder))
    await expect { (try? self.names(in: self.place).count) == 2 }
    await expect { window.notices.shownText(.info) == nil && !window.activePane.isMutating }
    XCTAssertEqual(window.notices.shownText(.warning), "Stays")
  }

  func testUndoTakesTheNoticeAway() async throws {
    let window = await windowWithDecoy()
    window.activePane.makeAliasOfTreeItem(try subject(folder))
    await expect { window.notices.shownText(.info) != nil }
    await harness.undo.undo()
    window.dropMadeNotices(where: harness.undo.wasRemovedHere)
    XCTAssertTrue(window.notices.isEmpty)
    XCTAssertEqual(try names(in: place), ["Work"])
  }

  func testAFolderThePaneShowsGetsASelectionAndNoNotice() async throws {
    let window = WindowState(startURL: place) { [harness] url in harness!.makePane(at: url) }
    let pane = window.activePane
    await pane.reloadAndWait()
    pane.compressTreeItem(try subject(folder))
    await expect { pane.selection == [self.place.path + "/Work.zip"] }
    XCTAssertTrue(window.notices.isEmpty)
  }

  func testExtractPutsTheFolderBesideTheArchive() async throws {
    let archive = try harness.zip(folder, as: "place/c.zip")
    let window = await windowWithDecoy()
    let row = try subject(archive)
    window.activePane.extractTreeItem(row, into: try XCTUnwrap(row.holder))
    await expect { window.notices.shownText(.info) != nil && !window.activePane.isMutating }
    XCTAssertEqual(try names(in: place), ["Work", "c", "c.zip"])
    assertDecoyUntouched(window.activePane)
  }

  // MARK: The pane shows the folder that goes

  func testThePaneLeavesAFolderTheUserTrashedWithoutAnAlert() async throws {
    let pane = await harness.pane(at: folder)
    pane.asksBeforeTrash = { false }
    pane.requestTrash(of: try subject(folder))
    // The pane finds the way up with references made at utility priority.
    let left = await waitUntil(watchEventDeadline) {
      pane.currentURL.lastPathComponent == "place"
    }
    XCTAssertTrue(left)
    XCTAssertNil(pane.alertMessage)
  }
}
