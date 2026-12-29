import AppKit
import XCTest

@MainActor
final class AppLayerTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    harness.tearDown()
  }

  func testEveryShortcutBelongsToARegisteredCommandAndPrintsLikeTheMenu() {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    for id in BuiltinShortcut.table.keys {
      XCTAssertNotNil(registry.descriptor(for: id), "\(id.rawValue) has a shortcut but no command")
    }
    XCTAssertEqual(BuiltinShortcut.of(.newFolder)?.display, "⇧⌘N")
    XCTAssertEqual(BuiltinShortcut.of(.toggleHidden)?.display, "⌃⌘H")
    let systemHide = BuiltinShortcut.table.values.filter {
      $0.key == "h" && ($0.modifiers == .command || $0.modifiers == [.command, .option])
    }
    XCTAssertTrue(systemHide.isEmpty, "⌘H and ⌥⌘H stay the system's Hide Ocelot / Hide Others")
    XCTAssertEqual(BuiltinShortcut.of(.goUp)?.display, "⌘↑")
    XCTAssertEqual(BuiltinShortcut.of(.moveToTrash)?.display, "⌘⌫")
    XCTAssertNotNil(
      registry.descriptor(for: .sortFoldersFirst), "Folders First is a command, not a bare toggle")
  }

  /// Context and tab menus render every command of their placement; a
  /// menu-bar command is shown only where a view names it (the menu bar,
  /// the toolbar, Properties, a submenu). A command no surface shows is dead
  /// weight: adding one means adding it here too.
  func testEveryMenuBarCommandIsShownSomewhere() {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    registry.registerFavoritesImport(into: FavoritesStore())
    let shown: Set<CommandID> = Set(
      [
        .about,
        .applyViewToAllFolders,
        .changeIcon,
        .checkForUpdates,
        .closeTab,
        .closeWindow,
        .connectToServer,
        .deletePermanently,
        .duplicate,
        .editLinkTarget,
        .editPath,
        .ejectVolume,
        .find,
        .goBack,
        .goForward,
        .goUp,
        .importFinderFavorites,
        .newFolder,
        .newTab,
        .nextTab,
        .openInNewWindow,
        .openTemplatesFolder,
        .openWithOther,
        .previousTab,
        .redo,
        .reload,
        .removeCustomIcon,
        .resetFolderView,
        .selectAll,
        .serverChanges,
        .showInFinder,
        .showOriginal,
        .sortByDate,
        .sortByKind,
        .sortByName,
        .sortBySize,
        .sortFoldersFirst,
        .sortReverse,
        .toggleHidden,
        .toggleLock,
        .toggleSidebar,
        .undo,
        .viewGallery,
        .viewGridLarge,
        .viewGridMedium,
        .viewGridSmall,
        .viewList,
        .welcome,
        .zoomIn,
        .zoomOut,
        .zoomReset,
      ] + DocumentKind.allCases.map(CommandID.newDocument))
    for id in registry.orderedIDs {
      guard let descriptor = registry.descriptor(for: id) else { continue }
      XCTAssertFalse(descriptor.title.isEmpty, "\(id.rawValue) has no title")
      guard descriptor.placement == .menuBar else { continue }
      XCTAssertTrue(shown.contains(id), "\(id.rawValue) is registered but no view shows it")
    }
  }

  /// A launch that finds changes to upload asks for their window before any
  /// scene has installed the action that opens it.
  func testTheServerChangesWindowAskedForEarlyOpensOnceItCan() {
    let opener = WindowOpener()
    var opened = 0
    opener.showServerChanges()
    XCTAssertEqual(opened, 0)
    opener.openServerChanges = { opened += 1 }
    XCTAssertEqual(opened, 1)
    let registry = CommandRegistry()
    registry.registerAppMenu(windowOpener: opener, openLink: { _ in })
    registry.performAppAction(.serverChanges)
    XCTAssertEqual(opened, 2)
  }

  /// With every window closed there is no pane, and the app menu still answers.
  func testAppMenuCommandsRunWithoutAPane() throws {
    let opener = WindowOpener()
    var links: [URL] = []
    let registry = CommandRegistry()
    registry.registerAppMenu(windowOpener: opener, openLink: { links.append($0) })
    registry.performAppAction(.checkForUpdates)
    XCTAssertEqual(links, [try XCTUnwrap(AppIdentity.releasesURL)])
    XCTAssertFalse(registry.isEnabled(.about, pane: nil), "pane commands stay pane commands")
  }

  func testTheAboutVersionIsTheVersionAndTheUTCBuildDate() {
    XCTAssertEqual(
      AboutPanelService.versionText(version: "0.2.0", buildDate: "2026-12-16"),
      "0.2.0 (2026-12-16)")
    XCTAssertEqual(AboutPanelService.versionText(version: "0.2.0", buildDate: nil), "0.2.0")
    XCTAssertEqual(AboutPanelService.versionText(version: "0.2.0", buildDate: ""), "0.2.0")
    XCTAssertEqual(AboutPanelService.versionText(version: nil, buildDate: nil), "?")
  }

  func testTheAboutCreditsCarryTheLegalNotices() throws {
    let credits = AboutPanelService.credits
    XCTAssertTrue(credits.string.contains("GNU General Public License"))
    XCTAssertTrue(credits.string.contains("NO WARRANTY"))
    var links: [URL] = []
    credits.enumerateAttribute(
      .link, in: NSRange(location: 0, length: credits.length)
    ) { value, _, _ in
      if let url = value as? URL { links.append(url) }
    }
    XCTAssertEqual(
      links,
      [
        try XCTUnwrap(AppIdentity.licenseURL), try XCTUnwrap(AppIdentity.repositoryURL),
        try XCTUnwrap(AppIdentity.termsURL),
      ])
  }

  /// Two commands on one key combination: the menu would fire only one of them.
  func testNoTwoBuiltinShortcutsShareKeys() {
    let entries = Array(BuiltinShortcut.table)
    for (index, first) in entries.enumerated() {
      for second in entries[(index + 1)...] where first.value.sameKeys(as: second.value) {
        XCTFail("\(first.key.rawValue) and \(second.key.rawValue) share \(first.value.display)")
      }
    }
  }

  func testOpenInNewWindowFromSearchResultsAsksForEachFolderWithItsResultsSelected() async throws {
    let sub = try harness.dir("sub")
    try harness.file("hit-top.txt")
    try harness.file("hit-nested.txt", in: sub)
    let opener = WindowOpener()
    var requests: [WindowRequest] = []
    opener.openRequest = { requests.append($0) }
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: opener)
    let pane = await harness.pane()
    pane.searchText = "hit"
    let found = await waitUntil {
      !pane.isSearchRunning && pane.searchResults.count == 2
        && pane.items.allSatisfy { $0.name.hasPrefix("hit") }
    }
    XCTAssertTrue(found)
    pane.selectAll()

    registry.perform(.openInNewWindow, pane: pane)
    let top = try XCTUnwrap(pane.items.first { $0.name == "hit-top.txt" })
    let nested = try XCTUnwrap(pane.items.first { $0.name == "hit-nested.txt" })
    let byFolder = Dictionary(
      uniqueKeysWithValues: requests.map { request in (request.folder, request.selection) })
    XCTAssertEqual(
      byFolder, [harness.root.standardizedFileURL: [top.id], sub.standardizedFileURL: [nested.id]])
    XCTAssertNotEqual(
      WindowRequest(folder: harness.root), WindowRequest(folder: harness.root),
      "equal requests would bring an existing window forward instead of opening one")
  }

  func testRecentServersNeverStoreCredentials() throws {
    let typed = try XCTUnwrap(NetworkMountService.url(fromTyped: "smb://user:secret@host/share"))
    XCTAssertEqual(
      NetworkMountService.strippingCredentials(typed).absoluteString,
      "smb://host/share")
    XCTAssertEqual(
      NetworkMountService.url(fromTyped: "server/share")?.absoluteString, "smb://server/share",
      "no scheme → smb")
    XCTAssertNil(
      NetworkMountService.url(fromTyped: "http://"), "a scheme without a host is not an address")
    XCTAssertNil(NetworkMountService.url(fromTyped: "   "))
    XCTAssertNil(
      NetworkMountService.url(fromTyped: "gopher://host"), "unsupported schemes are refused")
  }

  func testOnlyFileURLsHandedToTheAppAreRevealed() async {
    var received: [URL] = []
    OpenRequestDelegate.onOpen = { received = $0 }
    defer { OpenRequestDelegate.onOpen = nil }
    let delegate = OpenRequestDelegate()
    let file = harness.root
    delegate.application(
      NSApplication.shared, open: [URL(string: "https://evil.example/Users")!, file])
    _ = await waitUntil { !received.isEmpty }
    XCTAssertEqual(received, [file], "an https URL whose path exists on disk must not open a tab")
  }

  /// A double-clicked package goes to Install Plugin…, never into a window
  /// as a folder; everything else opens as before.
  func testPluginPackagesGoToTheInstallerAndTheRestToWindows() async throws {
    var opened: [URL] = []
    var packages: [URL] = []
    OpenRequestDelegate.onOpen = { opened = $0 }
    OpenRequestDelegate.onOpenPlugins = { packages = $0 }
    defer {
      OpenRequestDelegate.onOpen = nil
      OpenRequestDelegate.onOpenPlugins = nil
    }
    let package = harness.root.appendingPathComponent("Words.OCELOTPLUGIN")
    let folder = harness.root
    OpenRequestDelegate().application(NSApplication.shared, open: [package, folder])
    _ = await waitUntil { !opened.isEmpty && !packages.isEmpty }
    XCTAssertEqual(packages, [package])
    XCTAssertEqual(opened, [folder])
  }

  // MARK: Quit

  func testQuitHoldsTerminationUntilTheWorkIsDone() async {
    var replies: [Bool] = []
    var done = false
    OpenRequestDelegate.onTerminate = {
      try? await Task.sleep(for: .milliseconds(150))
      done = true
    }
    defer { OpenRequestDelegate.onTerminate = nil }
    let delegate = OpenRequestDelegate()
    delegate.replyToTermination = { replies.append($0) }
    XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
    XCTAssertTrue(replies.isEmpty, "the reply waits for the work")
    _ = await waitUntil { !replies.isEmpty }
    XCTAssertEqual(replies, [true])
    XCTAssertTrue(done, "the work finished before the reply")
  }

  func testQuitGoesAheadWhenTheWorkHangs() async {
    var replies: [Bool] = []
    OpenRequestDelegate.onTerminate = { try? await Task.sleep(for: .seconds(30)) }
    defer { OpenRequestDelegate.onTerminate = nil }
    let delegate = OpenRequestDelegate()
    delegate.terminationGrace = 0.2
    delegate.replyToTermination = { replies.append($0) }
    XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
    let replied = await waitUntil { !replies.isEmpty }
    XCTAssertTrue(replied, "a stuck flush does not keep the app from quitting")
    XCTAssertEqual(replies, [true], "and the reply comes exactly once")
  }

  func testQuitWithoutWorkTerminatesNow() {
    OpenRequestDelegate.onTerminate = nil
    XCTAssertEqual(
      OpenRequestDelegate().applicationShouldTerminate(NSApplication.shared), .terminateNow)
  }

  /// Quitting closes open sheets before it is known whether the app stays:
  /// whoever asked has to hear that it does.
  func testAQuitTheUserTookBackIsReported() {
    var stayed = 0
    var worked = false
    OpenRequestDelegate.confirmQuit = { false }
    OpenRequestDelegate.onQuitCancelled = { stayed += 1 }
    OpenRequestDelegate.onTerminate = { worked = true }
    defer {
      OpenRequestDelegate.confirmQuit = nil
      OpenRequestDelegate.onQuitCancelled = nil
      OpenRequestDelegate.onTerminate = nil
    }
    let delegate = OpenRequestDelegate()
    XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
    XCTAssertEqual(stayed, 1)
    XCTAssertFalse(worked)
  }

  func testWillTerminateSavesTheSessionBeforeTheNotificationReturns() throws {
    let persistence = try harness.makePersistence()
    let coordinator = SessionCoordinator(persistence: persistence)
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    coordinator.register(window)
    XCTAssertNil(try persistence.load()?.windows.first, "registering saves nothing")
    NotificationCenter.default.post(name: AppLifecycle.willTerminate, object: nil)
    XCTAssertEqual(
      try persistence.load()?.windows.count, 1,
      "saved synchronously: no task runs after this notification")
    withExtendedLifetime(window) {}
  }

  func testAnOpenRequestOpensABoundedNumberOfTabsAndSaysSo() async throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    coordinator.register(window)
    let folders = try (0..<(SessionCoordinator.maxOpenedFolders + 5)).map {
      try harness.dir("f\($0)")
    }
    coordinator.reveal(folders) { _, _ in XCTFail("a window exists") }
    let opened = await waitUntil { window.tabs.count == 1 + SessionCoordinator.maxOpenedFolders }
    XCTAssertTrue(opened, "\(window.tabs.count) tabs")
    XCTAssertEqual(
      window.notices.shownText(.info),
      "Opened \(SessionCoordinator.maxOpenedFolders) of \(folders.count) folders.")
    withExtendedLifetime(window) {}
  }

  func testInvalidCustomStartupPathShowsABannerInsteadOfSilence() async throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    coordinator.startupMode = { .custom }
    let missing = "/definitely/not/here/\(UUID())"
    coordinator.customStartPath = { missing }
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    coordinator.restoreIfNeeded(into: window)
    let bannerShown = await waitUntil { window.notices.shownText(.warning) != nil }
    XCTAssertTrue(bannerShown)
    XCTAssertEqual(
      window.activePane.currentURL, harness.root.standardizedFileURL, "the pane stays where it was")
  }

  func testRestoringAnUnreachableSessionFallsBackToHomeWithABanner() async throws {
    let persistence = try harness.makePersistence()
    let gone = harness.root.appendingPathComponent("gone-\(UUID())").path
    let alive = try harness.dir("alive")
    try persistence.save(
      AppSaveState(windows: [
        WindowSnapshot(
          tabs: [
            TabSnapshot(
              panes: [PaneSnapshot(path: gone, viewMode: "list")], layout: "single",
              activePaneIndex: 0),
            TabSnapshot(
              panes: [PaneSnapshot(path: alive.path, viewMode: "gallery")], layout: "single",
              activePaneIndex: 0),
          ],
          activeTabIndex: 1)
      ]))
    let home = try harness.dir("home")
    let coordinator = SessionCoordinator(persistence: persistence)
    coordinator.startupMode = { .restoreSession }
    coordinator.fallbackFolder = { home }
    let window = WindowState(startURL: harness.root) { [harness] url in
      harness!.makePane(at: url)
    }
    coordinator.restoreIfNeeded(into: window)
    let restored = await waitUntil { window.tabs.count == 2 }
    XCTAssertTrue(restored)
    XCTAssertEqual(
      window.tabs[0].activePane.currentURL, home.standardizedFileURL,
      "the unreachable tab shows Home")
    XCTAssertEqual(window.tabs[1].activePane.currentURL, alive.standardizedFileURL)
    XCTAssertEqual(
      window.tabs[1].activePane.viewMode, .list,
      "the folder's view decides the mode, not the session")
    XCTAssertTrue(window.notices.shownText(.warning)?.contains("restore") ?? false)
    for tab in window.tabs { tab.retire() }
  }

  func testAFolderHandedOverDuringLaunchSurvivesSessionRestore() async throws {
    let persistence = try harness.makePersistence()
    let saved = try harness.dir("saved")
    try persistence.save(
      AppSaveState(windows: [
        WindowSnapshot(
          tabs: [
            TabSnapshot(
              panes: [PaneSnapshot(path: saved.path, viewMode: "list")], layout: "single",
              activePaneIndex: 0)
          ],
          activeTabIndex: 0)
      ]))
    let coordinator = SessionCoordinator(persistence: persistence)
    coordinator.startupMode = { .restoreSession }
    let window = WindowState(startURL: harness.root) { [harness] url in
      harness!.makePane(at: url)
    }
    coordinator.register(window)
    coordinator.restoreIfNeeded(into: window)  // async: reachability probe first

    let handed = try harness.dir("handed")  // "Show in Finder" arrives meanwhile
    coordinator.reveal([handed]) { _, _ in XCTFail("a window exists; no new window needed") }
    let tabOpened = await waitUntil {
      window.tabs.contains { $0.url == handed.standardizedFileURL }
    }
    XCTAssertTrue(tabOpened)

    let restored = await waitUntil {
      window.tabs.contains { $0.url == saved.standardizedFileURL }
    }
    XCTAssertTrue(restored)
    XCTAssertEqual(
      window.tabs.map(\.url), [saved.standardizedFileURL, handed.standardizedFileURL],
      "restored tabs first, the handed-over folder kept after them")
    XCTAssertEqual(
      window.activeTab.url, handed.standardizedFileURL, "what the user asked for stays in front")
    for tab in window.tabs { tab.retire() }
  }

  /// The app runs on after its last window closes; the next window shows
  /// what the closed one showed, every time, not only at launch.
  func testAWindowOpenedWhenNoneIsLeftShowsTheClosedOnesTabs() async throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    coordinator.startupMode = { .restoreSession }
    var window = openWindow(in: coordinator)
    for name in ["first", "second"] {
      let folder = try harness.dir(name)
      window.newTab(startingAt: folder)
      let expected = window.tabs.map(\.url)
      coordinator.unregister(window)
      window.retire()

      window = openWindow(in: coordinator)
      let restored = await waitUntil { window.tabs.map(\.url) == expected }
      XCTAssertTrue(restored, "\(window.tabs.map(\.url))")
      XCTAssertEqual(window.activeTab.url, folder.standardizedFileURL)
    }
    window.retire()
  }

  func testAWindowBesideAnOpenOneOrAskedToShowAFolderKeepsItsFolder() async throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    coordinator.startupMode = { .restoreSession }
    let probes = ProbeCounter()
    coordinator.isReachable = { _ in
      await probes.count()
      return true
    }
    let first = openWindow(in: coordinator)
    first.newTab(startingAt: try harness.dir("work"))
    coordinator.save()
    let beside = openWindow(in: coordinator)
    coordinator.unregister(beside)
    coordinator.unregister(first)
    let asked = openWindow(in: coordinator, isUnspecified: false)

    // A restore probes its folders first: no probe, no restore on the way.
    try await Task.sleep(for: .milliseconds(100))
    let probed = await probes.total
    XCTAssertEqual(probed, 0)
    XCTAssertEqual(beside.tabs.count, 1)
    XCTAssertEqual(asked.tabs.count, 1)
    for window in [first, beside, asked] { window.retire() }
  }

  func testAReopenedWindowFollowsTheStartupSetting() async throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    let custom = try harness.dir("custom")
    coordinator.customStartPath = { custom.path }
    coordinator.startupMode = { .custom }
    let first = openWindow(in: coordinator)
    let opened = await waitUntil { first.activePane.currentURL == custom.standardizedFileURL }
    XCTAssertTrue(opened)
    first.activePane.navigate(to: try harness.dir("elsewhere"))
    coordinator.unregister(first)
    first.retire()

    let second = openWindow(in: coordinator)
    let reopened = await waitUntil { second.activePane.currentURL == custom.standardizedFileURL }
    XCTAssertTrue(reopened)
    second.retire()
  }

  /// macOS decodes the requests of windows that an older version left open.
  func testAWindowRequestOfAnOlderVersionStillDecodes() throws {
    let request = WindowRequest(folder: harness.root)
    let data = try JSONEncoder().encode(request)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("isUnspecified"))
    XCTAssertEqual(try JSONDecoder().decode(WindowRequest.self, from: data), request)
  }

  /// What the window's root view does when a window appears.
  private func openWindow(
    in coordinator: SessionCoordinator, isUnspecified: Bool = true
  ) -> WindowState {
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    coordinator.register(window)
    coordinator.restoreIfNeeded(into: window, isUnspecified: isUnspecified)
    return window
  }

  private actor ProbeCounter {
    private(set) var total = 0
    func count() { total += 1 }
  }

  /// A saved folder whose volume never answers (a dead share, an unplugged
  /// disk) costs one timeout: the other tabs are restored, that one shows
  /// Home, and the banner names it.
  func testAnUnreachableSavedFolderFallsBackToHomeWithABanner() async throws {
    let persistence = try harness.makePersistence()
    let kept = try harness.dir("kept")
    let gone = harness.root.appendingPathComponent("unplugged", isDirectory: true)
    let tabs = [kept, gone].map { url in
      TabSnapshot(
        panes: [PaneSnapshot(path: url.path, viewMode: "list")], layout: "single",
        activePaneIndex: 0)
    }
    try persistence.save(
      AppSaveState(windows: [WindowSnapshot(tabs: tabs, activeTabIndex: 0)]))
    let home = try harness.dir("home")
    let coordinator = SessionCoordinator(persistence: persistence)
    coordinator.startupMode = { .restoreSession }
    coordinator.fallbackFolder = { home }
    // The dead volume answers only once the test is over: a probe that
    // merely sleeps can still win the race when a loaded machine runs the
    // deadline late.
    let unplugged = DispatchSemaphore(value: 0)
    defer { unplugged.signal() }
    coordinator.isReachable = { url in
      guard url.lastPathComponent == "unplugged" else { return true }
      return await Reachability.check(url, timeout: 0.2) { _ in
        unplugged.wait()
        return true
      }
    }
    let window = WindowState(startURL: harness.root) { [harness] url in
      harness!.makePane(at: url)
    }
    coordinator.register(window)
    coordinator.restoreIfNeeded(into: window)
    let restored = await waitUntil(.seconds(30)) { window.notices.shownText(.warning) != nil }
    XCTAssertTrue(restored)
    XCTAssertEqual(
      window.tabs.map(\.url),
      [kept.standardizedFileURL, home.standardizedFileURL])
    let warning = window.notices.shownText(.warning) ?? ""
    XCTAssertTrue(warning.contains("unplugged"), warning)
    for tab in window.tabs { tab.retire() }
  }

  // MARK: G6

  /// Files from several folders open one tab per folder, each with its own
  /// files selected, not only the first file's folder.
  func testRevealOpensEveryFoldersTabWithItsItemsSelected() async throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    coordinator.register(window)
    let a = try harness.dir("a")
    let b = try harness.dir("b")
    let files = [
      try harness.file("1.txt", in: a), try harness.file("2.txt", in: b),
      try harness.file("3.txt", in: a),
    ]
    coordinator.revealSelected(files) { _, _ in XCTFail("a window exists") }
    let opened = await waitUntil { window.tabs.count == 3 }
    XCTAssertTrue(opened, "\(window.tabs.count) tabs")
    let selected = await waitUntil {
      window.tabs.dropFirst().map { $0.activePane.selection.count } == [2, 1]
    }
    XCTAssertTrue(selected, "\(window.tabs.map(\.activePane.selection))")
    let groups = SessionCoordinator.byParent(files)
    XCTAssertEqual(groups.map(\.folder.lastPathComponent), ["a", "b"])
    withExtendedLifetime(window) {}
  }

  /// With no window open, the new one shows the first folder with its items selected.
  func testRevealWithNoWindowAsksForOneWithTheSelection() throws {
    let coordinator = SessionCoordinator(persistence: try harness.makePersistence())
    let file = try harness.file("x.txt", in: try harness.dir("only"))
    var asked: [(URL, Set<FileItem.ID>)] = []
    coordinator.revealSelected([file]) { asked.append(($0, $1)) }
    XCTAssertEqual(asked.first?.0.lastPathComponent, "only")
    XCTAssertEqual(asked.first?.1, [file.standardizedFileURL.path])
  }

  /// A session written by a newer Ocelot is never overwritten by this one.
  func testANewerSessionIsReadOnly() throws {
    let persistence = try harness.makePersistence()
    let domain = persistence.defaults
    domain.set(99, forKey: PersistenceService.Key.version)
    domain.set(["/kept"], forKey: PersistenceService.Key.favorites)
    let coordinator = SessionCoordinator(persistence: persistence)
    XCTAssertTrue(coordinator.isReadOnly)
    coordinator.save()
    XCTAssertEqual(domain.integer(forKey: PersistenceService.Key.version), 99)
    XCTAssertEqual(domain.stringArray(forKey: PersistenceService.Key.favorites), ["/kept"])
  }
}
