import XCTest

/// A message names the real cause, and a button does something real where it
/// is shown: each text and button here is also looked for where it does not
/// belong.
@MainActor
final class RealCauseTests: XCTestCase {
  private var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func archive() throws -> URL {
    let folder = try harness.dir("content")
    try harness.file("a.txt", in: folder)
    try harness.file("b.txt", in: try harness.dir("inner", in: folder))
    return try harness.zip(folder, as: "content.zip")
  }

  // MARK: Addresses

  /// A path means something on this Mac only.
  func testAnAddressIsCompleteOrAbsent() throws {
    XCTAssertEqual(LocationText.address(of: URL(fileURLWithPath: "/tmp/a")), "/tmp/a")
    let server = try XCTUnwrap(URL(string: "sftp://host.test/folder/"))
    XCTAssertEqual(LocationText.address(of: server), "sftp://host.test/folder/")
    let shares = try XCTUnwrap(PlaceURL.url(for: .server(scheme: "smb", host: "nas.local")))
    XCTAssertEqual(LocationText.address(of: shares), "smb://nas.local")
    for place in [Place.recents, .shared, .airDrop, .tag("Red")] {
      let url = try XCTUnwrap(PlaceURL.url(for: place))
      XCTAssertNil(LocationText.address(of: url), "\(place)")
    }
  }

  // MARK: Links

  private func prompt(for target: String) async throws -> BrokenLinkPrompt {
    let link = harness.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.items.first { $0.name == "link" })
    pane.open([item.id])
    let asked = await waitUntil { pane.brokenLink != nil }
    XCTAssertTrue(asked)
    return try XCTUnwrap(pane.brokenLink)
  }

  func testALinkToAnUnpluggedDiskIsNotOfferedToTheTrash() async throws {
    let target = "/Volumes/\(UUID().uuidString)/a.txt"
    let prompt = try await prompt(for: target)
    XCTAssertEqual(prompt.problem, .diskAway(target))
    XCTAssertFalse(prompt.offersRepair)
  }

  func testALinkWhoseOriginalIsDeletedIs() async throws {
    let target = harness.root.path + "/none"
    let prompt = try await prompt(for: target)
    XCTAssertEqual(prompt.problem, .originalGone(target))
    XCTAssertTrue(prompt.offersRepair)
  }

  func testAnAliasWithoutAPathIsNotCalledDeleted() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.items.first { $0.url.path == file.path })
    XCTAssertEqual(BrokenLinkPrompt(item: item, link: nil).problem, .unknown)
  }

  // MARK: Deletion

  /// In the Trash there is no Trash to put an item back from.
  func testInsideTheTrashOnlyThePermanentQuestionIsAsked() async throws {
    try FileManager.default.createDirectory(at: harness.trash, withIntermediateDirectories: true)
    let old = try harness.file("old.txt", in: harness.trash)
    let pane = await harness.pane(at: harness.trash)
    pane.asksBeforeTrash = { true }
    pane.selection = [old.standardizedFileURL.path]
    pane.requestTrash()
    pane.load(silent: true)  // the folder refreshes while its Trash is looked for
    let asked = await waitUntil {
      pane.pendingPermanentDelete != nil || pane.pendingTrash != nil
    }
    XCTAssertTrue(asked)
    XCTAssertNil(pane.pendingTrash)
    XCTAssertNotNil(pane.pendingPermanentDelete)
  }

  func testAnItemGoneBeforeTheAnswerIsSaidToBeGone() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.asksBeforeTrash = { true }
    pane.selection = [file.path]
    pane.requestTrash()
    try FileManager.default.removeItem(at: file)
    pane.confirmTrash()
    let told = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(told)
    XCTAssertEqual(
      pane.alertMessage, "“\(NameDirection.isolated("a.txt"))” is no longer available.")
    XCTAssertTrue(pane.alertIsNotice, "nothing failed")
    pane.alertMessage = "x failed"
    XCTAssertFalse(pane.alertIsNotice, "the next message is judged anew")
  }

  // MARK: Archives

  func testAFolderGoneFromAnArchiveLeavesTheArchiveOpen() async throws {
    let archive = try archive()
    let pane = await harness.pane(at: ArchiveURL.url(archiveFile: archive, innerPath: "gone"))
    let shown = await waitUntil {
      pane.currentURL == ArchiveURL.root(of: archive) && !pane.items.isEmpty
    }
    XCTAssertTrue(shown, "\(pane.currentURL)")
    XCTAssertEqual(
      pane.alertMessage, "“\(NameDirection.isolated("gone"))” is no longer available.")
  }

  func testAWrongPasswordIsSaidOnlyAfterAPassword() async throws {
    let folder = try harness.dir("secret")
    try harness.file("a.txt", in: folder, bytes: 200)
    let archive = try harness.zip(folder, as: "secret.zip", password: "right")
    let pane = await harness.pane(at: ArchiveURL.root(of: archive))
    let item = try XCTUnwrap(pane.items.first)
    pane.selection = [item.id]
    pane.copySelection()
    let asked = await waitUntil { pane.passwordPrompt != nil }
    XCTAssertTrue(asked)
    XCTAssertEqual(pane.passwordPrompt?.wasTried, false)
    let prompt = try XCTUnwrap(pane.passwordPrompt)
    pane.submitPassword("wrong", for: prompt)
    let askedAgain = await waitUntil { pane.passwordPrompt?.wasTried == true }
    XCTAssertTrue(askedAgain)
  }

  // MARK: Commands

  /// A share that is not mounted is a name: there is nothing to copy or preview.
  func testAnUnmountedShareOffersOnlyWhatMountsIt() async throws {
    let pane = await harness.pane()
    let folder = try harness.dir("folder")
    await pane.reloadAndWait()
    let mounted = try XCTUnwrap(pane.items.first { $0.name == folder.lastPathComponent })
    pane.currentURL = try XCTUnwrap(PlaceURL.url(for: .server(scheme: "smb", host: "nas.local")))
    XCTAssertTrue(pane.canRead([mounted]))
    let server = try XCTUnwrap(NetworkServer.serverURL(scheme: "smb", host: "nas.local"))
    let share = try XCTUnwrap(NetworkShare(name: "Media", mountPath: nil).item(onServer: server))
    XCTAssertFalse(pane.canRead([share]))
    XCTAssertFalse(pane.canOpenElsewhere([share]))
  }

  func testNothingIsPastedIntoSearchResults() async throws {
    try harness.file("a.txt")
    let pane = await harness.pane()
    XCTAssertTrue(pane.takesNewItems)
    pane.searchText = "a"
    let found = await waitUntil { pane.showsSearchResults }
    XCTAssertTrue(found)
    XCTAssertFalse(pane.takesNewItems)
  }

  func testAddToFavoritesActsOnWhatItWasEnabledFor() async throws {
    let one = try harness.dir("one")
    let two = try harness.dir("two")
    let pane = await harness.pane()
    let folders = pane.items.filter(\.isNavigable)
    XCTAssertEqual(
      Set(pane.favoriteTargets(for: folders).map(\.path)),
      [one.standardizedFileURL.path, two.standardizedFileURL.path])
    XCTAssertEqual(pane.favoriteTargets(for: []), [pane.currentURL])
  }

  // MARK: Sizes

  func testASizeWithAnUnreadableFolderInsideIsALowerBound() throws {
    let entry = FolderSizeCache.Entry(
      mtime: 0, bytes: 5_000, files: 1, folders: 1, hasUnreadable: true)
    XCTAssertFalse(entry.isExact)
    XCTAssertTrue(
      InfoPanelText.folderSize(known: entry, counting: false, live: nil).contains(">"))
    let whole = FolderSizeCache.Entry(mtime: 0, bytes: 5_000, files: 1, folders: 1)
    XCTAssertTrue(whole.isExact)
  }

  /// The walk is finished: measuring again would find no more.
  func testAnUnreadableFolderIsNotedAndSurvivesTheDatabase() async throws {
    let outer = try harness.dir("outer")
    let closed = try harness.dir("closed", in: outer)
    try harness.file("a.txt", in: outer, bytes: 5_000)
    chmod(closed.path, 0)
    defer { chmod(closed.path, 0o755) }
    let outcome = await FolderSizer.size(of: outer)
    XCTAssertTrue(outcome.total.complete)
    XCTAssertTrue(outcome.total.hasUnreadable)

    let store = try FolderSizeStore(
      fileURL: harness.root.appendingPathComponent("sizes.sqlite"))
    try await store.upsert([
      FolderSizeStore.Row(
        path: outer.path, volume: "v", mtime: 1, bytes: 5, files: 1, folders: 1, complete: true,
        hasUnreadable: true)
    ])
    let row = try await store.rows(parent: outer.path).first
    XCTAssertEqual(row?.complete, true)
    XCTAssertEqual(row?.hasUnreadable, true)
  }
}
