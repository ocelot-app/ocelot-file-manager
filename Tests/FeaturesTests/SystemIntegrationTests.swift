import AppKit
import XCTest

/// Services menu, front-window tracking, Finder favorites import,
/// the command line tool. Private pasteboards only; never the general one.
@MainActor
final class SystemIntegrationTests: XCTestCase {
  var harness: PaneHarness!
  private var pasteboards: [NSPasteboard] = []

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    for pasteboard in pasteboards { pasteboard.releaseGlobally() }
    ServicesProvider.onOpen = nil
    ServicesProvider.onReveal = nil
    harness.tearDown()
  }

  private func pasteboard(with objects: [NSPasteboardWriting]) -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("OcelotTests-\(UUID().uuidString)"))
    board.clearContents()
    board.writeObjects(objects)
    pasteboards.append(board)
    return board
  }

  // MARK: Services

  func testServicesHandOverFileURLsOnlyOnceEachAndSayWhenThereAreNone() throws {
    let file = try harness.file("a.txt")
    let folder = try harness.dir("Folder")
    var opened: [URL] = []
    var revealed: [URL] = []
    ServicesProvider.onOpen = { opened = $0 }
    ServicesProvider.onReveal = { revealed = $0 }
    let provider = ServicesProvider()
    let board = pasteboard(with: [
      file as NSURL, folder as NSURL, file as NSURL,
      NSURL(string: "https://example.com/a.txt") ?? NSURL(),
    ])
    var error: NSString = ""
    provider.openInOcelot(board, userData: nil, error: &error)
    XCTAssertEqual(
      opened.map(\.lastPathComponent), ["a.txt", "Folder"], "web links dropped, duplicates once")
    provider.revealInOcelot(board, userData: nil, error: &error)
    XCTAssertEqual(revealed.count, 2)
    XCTAssertEqual(error, "", "no error when something was handed over")

    let textOnly = pasteboard(with: ["just text" as NSString])
    provider.openInOcelot(textOnly, userData: nil, error: &error)
    XCTAssertNotEqual(error, "", "the Services menu tells the user nothing arrived")
  }

  func testAServicesRequestIsCappedAtItsLimit() throws {
    let many = (0..<(ServicesProvider.maxItems + 10)).map { index in
      NSURL(fileURLWithPath: harness.root.appendingPathComponent("f\(index)").path)
    }
    XCTAssertEqual(
      ServicesProvider.fileURLs(on: pasteboard(with: many)).count, ServicesProvider.maxItems)
  }

  // MARK: Reveal and the front window

  func testRevealSelectsFoldersTooAndTheLastKeyWindowIsTheFrontOne() async throws {
    let session = SessionCoordinator(persistence: try harness.makePersistence())
    let first = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    let second = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    session.register(first)
    session.register(second)
    XCTAssertTrue(session.frontmostWindow === first)
    session.windowBecameKey(second)
    XCTAssertTrue(session.frontmostWindow === second, "the window used last is where requests land")

    let folder = try harness.dir("Projects")
    session.revealSelected([folder]) { _, _ in XCTFail("a window exists") }
    let selected = await waitUntil {
      second.activePane.selection == [folder.standardizedFileURL.path]
    }
    XCTAssertTrue(selected, "the folder is shown selected in its parent, not opened")
    XCTAssertEqual(second.activePane.currentURL, harness.root.standardizedFileURL)
    XCTAssertEqual(session.frontmostSelection.map(\.lastPathComponent), ["Projects"])
    for window in [first, second] {
      for tab in window.tabs { tab.retire() }
    }
  }

  func testANoticeFromTheLaunchWaitsForTheFirstWindowAndShowsInOneOnly() throws {
    let session = SessionCoordinator(persistence: try harness.makePersistence())
    session.notifyOnceWindowOpens("updated")
    let first = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    let second = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    session.register(first)
    session.register(second)
    XCTAssertEqual(first.notices.shownText(.info), "updated")
    XCTAssertTrue(second.notices.isEmpty, "one message, not one per window")
    session.notifyOnceWindowOpens("later")
    XCTAssertEqual(first.notices.stacks.first?.count, 2, "with a window open it is posted at once")
    for window in [first, second] {
      for tab in window.tabs { tab.retire() }
    }
  }

  // MARK: Finder favorites

  private func finderList(_ folders: [URL]) throws -> URL {
    let items = try folders.map { folder in ["Bookmark": try folder.bookmarkData()] }
    let data = try NSKeyedArchiver.archivedData(
      withRootObject: ["items": items], requiringSecureCoding: false)
    let url = harness.root.appendingPathComponent("favorites.sfl3")
    try data.write(to: url)
    return url
  }

  func testFavoriteNamesAreResolvedOffTheMainActorAndShownAtOnce() async throws {
    // A colon in a file name is shown as a slash: the display name differs
    // from the name on disk, so its arrival can be seen.
    let folder = try harness.dir("Notes:2026")
    XCTAssertNotEqual(StandardLocations.displayName(for: folder), "Notes:2026")
    let store = FavoritesStore(paths: [folder.path])
    let entry = try XCTUnwrap(
      store.favorites.first { $0.url.path == folder.standardizedFileURL.path })
    XCTAssertEqual(
      entry.name, "Notes:2026", "the folder's own name until the display name is known")
    let resolved = await waitUntil {
      store.favorites.contains {
        $0.url.path == folder.standardizedFileURL.path
          && $0.name == StandardLocations.displayName(for: folder)
      }
    }
    XCTAssertTrue(resolved)
  }

  func testImportAddsOnlyNewFoldersAndSaysWhatHappened() async throws {
    let store = FavoritesStore()
    let work = try harness.dir("Work")
    let music = try harness.dir("Music")
    store.add(work)
    let list = try finderList([work, music])
    let message = await FinderFavoritesImporter.importFolders(into: store, listFiles: [list])
    XCTAssertTrue(store.isFavorite(music))
    XCTAssertEqual(
      store.paths.filter { $0.hasSuffix("/Work") }.count, 1, "already there: not added twice")
    XCTAssertEqual(message.text, String(localized: "Imported \(1) folders from Finder’s sidebar."))
    XCTAssertEqual(message.level, .info)
    let again = await FinderFavoritesImporter.importFolders(into: store, listFiles: [list])
    XCTAssertEqual(
      again.text, String(localized: "Every folder in Finder’s sidebar is already in Favorites."))
    XCTAssertEqual(again.level, .info)
  }

  func testImportExplainsAMissingOrPrivateList() async throws {
    let store = FavoritesStore()
    let missing = await FinderFavoritesImporter.importFolders(
      into: store, listFiles: [harness.root.appendingPathComponent("none.sfl3")])
    XCTAssertEqual(missing.text, String(localized: "Finder’s sidebar list was not found."))
    XCTAssertEqual(missing.level, .warning, "nothing was imported")
    let list = try finderList([])
    XCTAssertEqual(chmod(list.path, 0o000), 0)
    defer { chmod(list.path, 0o644) }
    let denied = await FinderFavoritesImporter.importFolders(into: store, listFiles: [list])
    XCTAssertTrue(denied.text.contains("Full Disk Access"), denied.text)
    XCTAssertEqual(denied.level, .warning)
    XCTAssertEqual(
      store.paths, FavoritesStore.defaultURLs.map(\.path), "nothing changes on failure")
  }

  func testImportStopsWhenFavoritesAreFull() async throws {
    let store = FavoritesStore()
    for index in 0..<SessionLimits.maxFavorites {
      store.add(harness.root.appendingPathComponent("existing\(index)"))
    }
    let list = try finderList([try harness.dir("One"), try harness.dir("Two")])
    let message = await FinderFavoritesImporter.importFolders(into: store, listFiles: [list])
    XCTAssertEqual(
      message.text,
      String(localized: "Imported \(0) of \(2) folders from Finder’s sidebar: Favorites are full."))
    XCTAssertEqual(message.level, .warning, "not everything was imported")
  }

  func testTheImportCommandIsRegistered() {
    let registry = CommandRegistry()
    registry.registerFavoritesImport(into: FavoritesStore())
    XCTAssertEqual(
      registry.title(for: .importFinderFavorites), String(localized: "Import Favorites from Finder")
    )
  }

  // MARK: Command line tool

  func testSettingsInstallTheToolIntoTheChosenFolder() async throws {
    let bin = harness.root.appendingPathComponent("bin")
    let model = CommandLineToolModel(directory: bin, bundleID: AppIdentity.releaseBundleID)
    await model.refresh()
    XCTAssertEqual(model.status, .notInstalled)
    await model.install()
    XCTAssertEqual(model.status, .installed)
    XCTAssertTrue(
      FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("ocelot").path))
    XCTAssertTrue(model.displayPath.hasSuffix("/bin/ocelot"))

    try "#!/bin/sh\n".write(
      to: bin.appendingPathComponent("ocelot"), atomically: true, encoding: .utf8)
    await model.install()
    XCTAssertEqual(model.status, .occupied)
    XCTAssertEqual(
      model.message,
      String(
        localized: "Another file is already there; it was left alone. Copy the script instead."))
  }

  // MARK: Eject

  func testBusyDisksAreRecognisedAndTheirHoldersNamed() {
    let busy = NSError(domain: NSOSStatusErrorDomain, code: -47)
    XCTAssertTrue(WorkspaceService.isVolumeBusy(busy))
    XCTAssertTrue(WorkspaceService.isVolumeBusy(NSError(domain: NSPOSIXErrorDomain, code: 16)))
    XCTAssertFalse(WorkspaceService.isVolumeBusy(NSError(domain: NSOSStatusErrorDomain, code: -43)))

    let output = Data(
      "p100\ncmds_stores\nn/Volumes/X\np200\ncTerminal\np300\ncOcelotFM\np101\ncmds_stores\n".utf8)
    XCTAssertEqual(
      WorkspaceService.programNames(fromLsof: output, ownPID: 300, ownName: "Ocelot File Manager"),
      ["mds_stores", "Terminal", "Ocelot File Manager"], "each once; this app by its full name")
    XCTAssertEqual(WorkspaceService.programNames(fromLsof: Data(), ownPID: 1, ownName: "x"), [])
    let many = Data((0..<20).map { "p\($0)\ncprog\($0)\n" }.joined().utf8)
    XCTAssertEqual(
      WorkspaceService.programNames(fromLsof: many, ownPID: 0, ownName: "x").count,
      WorkspaceService.maxProgramNames)
  }

  /// Before an eject the window's panes on the disk go Home, and a second
  /// click while it runs is ignored.
  func testEjectingLeavesTheVolumeAndTakesOneClickAtATime() async throws {
    let disk = try harness.dir("Disk")
    let other = try harness.dir("Other")
    let window = WindowState(startURL: disk) { [harness] url in harness!.makePane(at: url) }
    defer { for tab in window.tabs { tab.retire() } }
    let sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    defer { sidebar.retire() }
    let volume = StandardLocations.Volume(
      url: disk, name: "Disk", isInternal: false, isNetwork: false,
      isRootFileSystem: false, totalCapacity: nil, availableCapacity: nil)
    XCTAssertTrue(sidebar.beginEjecting(volume))
    XCTAssertFalse(sidebar.beginEjecting(volume), "already on its way out")
    XCTAssertTrue(sidebar.ejecting.contains(volume.id))
    sidebar.endEjecting(volume)
    XCTAssertTrue(sidebar.ejecting.isEmpty)

    let home = try harness.dir("Home")
    window.leaveVolume(at: disk, to: home)
    XCTAssertEqual(window.activePane.currentURL, home.standardizedFileURL)
    window.activePane.navigate(to: other)
    window.leaveVolume(at: disk, to: home)
    XCTAssertEqual(
      window.activePane.currentURL, other.standardizedFileURL, "a pane elsewhere stays")
  }
}
