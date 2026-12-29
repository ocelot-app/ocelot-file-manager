import Foundation
import Observation

/// Owns persistence: favorites + every window's tabs + the modules' lists.
/// Windows register themselves; saves happen on window close, on quit and on
/// favorites or list changes.
@MainActor
final class SessionCoordinator: ModuleListStorage {
  private struct Weak { weak var window: WindowState? }
  private var windows: [Weak] = []
  private let persistence: PersistenceService
  let favorites: FavoritesStore
  /// Lists a module keeps with the session, kept as loaded when no module reads them.
  private var moduleLists: [String: [BookmarkedPath]]
  private(set) var saved: AppSaveState?
  /// The session on disk was written by a newer Ocelot: this run never
  /// saves, or it would overwrite that session (and the favorites) with its own.
  private(set) var isReadOnly = false
  private var restoredOnce = false
  private var terminateObserver: NSObjectProtocol?
  /// Where the first window starts (Settings ▸ General); tests pass their own
  /// instead of writing the shared defaults domain.
  var startupMode: () -> AppSettings.StartupMode = { AppSettings.startupMode }
  var customStartPath: () -> String = { AppSettings.customStartPath }
  /// Whether a saved folder can be shown: a 2 s race against a probe that may
  /// hang on a dead share. Tests inject their own.
  var isReachable: @Sendable (URL) async -> Bool = { await Reachability.check($0) }
  /// What a tab shows when its saved folder cannot be reached. Tests pass a
  /// folder of their own: a test never lists the user's Home.
  var fallbackFolder: () -> URL = { StandardLocations.home }

  init(persistence: PersistenceService = PersistenceService()) {
    self.persistence = persistence
    var loaded: AppSaveState?
    do { loaded = try persistence.load() } catch {
      NSLog("SessionCoordinator: saved state ignored: %@", String(describing: error))
      if case PersistenceError.newerVersion = error {
        isReadOnly = true
        NSLog("SessionCoordinator: a newer Ocelot wrote the session; this run will not save it")
      }
    }
    saved = loaded
    // No saved session yet: Desktop, Documents and Downloads to start with.
    favorites = FavoritesStore(paths: loaded?.favorites ?? FavoritesStore.defaultURLs.map(\.path))
    moduleLists = loaded?.moduleLists ?? [:]
    favorites.onChange = { [weak self] _ in self?.save() }
    // Synchronous on purpose: the process exits right after this notification,
    // before any queued task would run (the delegate's quit path saves first;
    // this covers a termination that skips it).
    terminateObserver = NotificationCenter.default.addObserver(
      forName: AppLifecycle.willTerminate, object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.save() }
    }
  }

  /// Opened from outside (default folder handler / "Show in Finder" relay):
  /// folders open as a new tab; files open their parent folder with the files
  /// selected. Falls back to a new window when none is open. The folder-or-file
  /// probe touches the disk, so it runs off the main actor: a revealed path on
  /// a dead share must not freeze the UI.
  func reveal(_ urls: [URL], openWindow: @escaping @MainActor (URL, Set<FileItem.ID>) -> Void) {
    // `open -a` and the CLI pass whatever they were given: the probe below
    // stats each one, so a request is cut before it runs.
    let requested = Array(urls.prefix(Self.maxRevealedItems))
    Task {
      let folders = await Task.detached {
        requested.filter { FSAccess.isReadableDirectory($0) }
      }.value
      let folderSet = Set(folders)
      let files = requested.filter { !folderSet.contains($0) }
      reveal(folders: folders, files: files, openWindow: openWindow)
    }
  }

  /// Items one request may name; the tabs they open are capped separately.
  static let maxRevealedItems = 1_000

  /// "Reveal in Ocelot": every item, folders too, shown selected in its folder.
  func revealSelected(
    _ urls: [URL], openWindow: @escaping @MainActor (URL, Set<FileItem.ID>) -> Void
  ) {
    reveal(folders: [], files: Array(urls.prefix(Self.maxRevealedItems)), openWindow: openWindow)
  }

  /// Every open browser window, the one the user worked in last first (AppleScript).
  var orderedWindows: [WindowState] { windows.compactMap(\.window) }

  /// The window the user worked in last: Services, the CLI and Shortcuts act there.
  var frontmostWindow: WindowState? { windows.compactMap(\.window).first }

  /// The frontmost pane's selection as files on disk (Shortcuts ▸ Get Selection).
  var frontmostSelection: [URL] {
    frontmostWindow?.activePane.selectedItems.map(\.url).filter(\.isFileURL) ?? []
  }

  /// A window became key: it moves to the front of the list.
  func windowBecameKey(_ window: WindowState) {
    windows.removeAll { $0.window == nil || $0.window === window }
    windows.insert(Weak(window: window), at: 0)
  }

  /// Tabs one request may open (`open -a`, Services, the CLI pass whatever they
  /// were given): thousands of listings at once would freeze the app for minutes.
  static let maxOpenedFolders = 20

  private func reveal(
    folders: [URL], files: [URL], openWindow: (URL, Set<FileItem.ID>) -> Void
  ) {
    let parents = Self.byParent(files)
    guard let window = windows.compactMap(\.window).first else {
      // A new window shows one folder; the first named one, with its items selected.
      if let folder = folders.first {
        openWindow(folder, [])
      } else if let first = parents.first {
        openWindow(first.folder, first.itemIDs)
      }
      return
    }
    let total = folders.count + parents.count
    var opened = 0
    for folder in folders where opened < Self.maxOpenedFolders {
      window.newTab(startingAt: folder)
      opened += 1
    }
    for parent in parents where opened < Self.maxOpenedFolders {
      window.newTab(startingAt: parent.folder).activePane.selectWhenListed(parent.itemIDs)
      opened += 1
    }
    if total > Self.maxOpenedFolders {
      window.post(
        String(localized: "Opened \(Self.maxOpenedFolders) of \(total) folders."), level: .info)
    }
    WindowService.activateApp()
  }

  /// Files grouped by their folder, folders in the order they first appear.
  static func byParent(_ files: [URL]) -> [(folder: URL, itemIDs: Set<FileItem.ID>)] {
    var groups: [(folder: URL, itemIDs: Set<FileItem.ID>)] = []
    var indexByFolder: [String: Int] = [:]
    for file in files {
      let folder = file.deletingLastPathComponent().standardizedFileURL
      let id = file.standardizedFileURL.path
      if let index = indexByFolder[folder.path] {
        groups[index].itemIDs.insert(id)
      } else {
        indexByFolder[folder.path] = groups.count
        groups.append((folder, [id]))
      }
    }
    return groups
  }

  /// In-app notice in the first live window.
  func notify(_ text: String, level: NoticeLevel) {
    guard let window = windows.compactMap(\.window).first else { return }
    window.post(text, level: level)
  }

  /// Notices from the launch itself, before any window is there.
  private var noticesForFirstWindow: [String] = []

  /// Information for the first live window, or for the next one that opens.
  func notifyOnceWindowOpens(_ text: String) {
    if let window = windows.compactMap(\.window).first {
      window.post(text, level: .info)
    } else {
      noticesForFirstWindow.append(text)
    }
  }

  /// A plugin's `notify`, in the first live window, under the plugin's name.
  func notify(_ notice: PluginNotice) {
    guard let window = windows.compactMap(\.window).first else { return }
    window.post(notice)
  }

  func register(_ window: WindowState) {
    windows.removeAll { $0.window == nil }
    windows.append(Weak(window: window))
    for text in noticesForFirstWindow { window.post(text, level: .info) }
    noticesForFirstWindow = []
    windowWaiters.removeValue(forKey: window.id)?.resume(returning: window)
  }

  /// Scripts waiting for a window they asked for (`make new Finder window`), by its id.
  private var windowWaiters: [UUID: CheckedContinuation<WindowState?, Never>] = [:]

  /// The window with this id once it has registered, or nil after `timeout`
  /// (a window that never opens must not keep a script waiting).
  func window(withID id: UUID, within timeout: Duration) async -> WindowState? {
    if let open = orderedWindows.first(where: { $0.id == id }) { return open }
    return await withCheckedContinuation { continuation in
      windowWaiters.removeValue(forKey: id)?.resume(returning: nil)  // one waiter per id
      windowWaiters[id] = continuation
      // Strong: every continuation is resumed, by `register` or by this timer.
      Task {
        try? await Task.sleep(for: timeout)
        self.windowWaiters.removeValue(forKey: id)?.resume(returning: nil)
      }
    }
  }

  func unregister(_ window: WindowState) {
    save()  // capture the closing window's tabs first
    windows.removeAll { $0.window == nil || $0.window === window }
  }

  /// The window closed, or SwiftUI only closed it to open it again: it leaves
  /// the list at once and stops its work a little later.
  func windowDisappeared(
    _ window: WindowState, grace: Duration = WindowState.returnGrace
  ) {
    unregister(window)
    window.retireUnlessShownAgain(within: grace)
  }

  /// A window that disappeared is on the screen again, with the same state.
  func windowReappeared(_ window: WindowState) {
    window.cancelRetirement()
    guard !orderedWindows.contains(where: { $0 === window }) else { return }
    register(window)
  }

  func moduleList(_ key: String) -> [BookmarkedPath] { moduleLists[key] ?? [] }

  func setModuleList(_ list: [BookmarkedPath], for key: String) {
    moduleLists[key] = list
    save()
  }

  func save() {
    let live = windows.compactMap(\.window)
    var state = AppSaveState(
      favorites: favorites.paths, windows: live.map { $0.snapshot() }, moduleLists: moduleLists)
    if state.windows.isEmpty, let previous = saved?.windows { state.windows = previous }
    saved = state
    guard !isReadOnly else { return }  // kept in memory only, for a window reopened in this run
    do { try persistence.save(state) } catch {
      NSLog("SessionCoordinator: save failed: %@", error.localizedDescription)
    }
  }

  /// The first window restores the saved session (or the custom folder) WITHOUT
  /// blocking launch: the window shows Home at once, paths are validated with a
  /// 2 s reachability race, and unreachable ones fall back to Home with a banner.
  /// The app outlives its last window, so a window opened when none is left does
  /// the same: closing the window and opening it again must not lose the place.
  /// `isUnspecified` is false for a window that was asked to show Home itself.
  func restoreIfNeeded(into window: WindowState, isUnspecified: Bool = false) {
    let isOnlyWindow = orderedWindows.allSatisfy { $0 === window }
    guard !restoredOnce || (isUnspecified && isOnlyWindow) else { return }
    restoredOnce = true
    // Probe runs hook the start pane; the saved session must not replace it.
    if DebugProbes.startPath != nil { return }
    switch startupMode() {
    case .home:
      return
    case .custom:
      restoreCustomFolder(into: window)
    case .restoreSession:
      guard let snapshot = saved?.windows.first, !snapshot.tabs.isEmpty else { return }
      restore(snapshot, into: window)
    }
  }

  private func restoreCustomFolder(into window: WindowState) {
    let typed = customStartPath()
    guard let url = FSAccess.directoryURL(fromTyped: typed) else {
      window.post(
        String(
          localized:
            "The startup folder “\(NameDirection.isolated(typed))” is not a valid path. Showing Home instead."
        ), level: .warning)
      return
    }
    Task { @MainActor in
      if await isReachable(url) {
        window.activePane.navigate(to: url)
      } else {
        window.post(
          String(
            localized:
              "Couldn’t open the startup folder “\(NameDirection.isolated(url.lastPathComponent))”. Showing Home instead."
          ), level: .warning)
      }
    }
  }

  /// Every saved pane path is probed at the same time, so N unreachable
  /// folders cost one timeout, not N.
  private func restore(_ snapshot: WindowSnapshot, into window: WindowState) {
    Task { @MainActor in
      let wanted = snapshot.tabs.map { tab in
        tab.panes.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
      }
      let reachable = await Self.reachability(of: wanted.flatMap { $0 }, probe: isReachable)
      var lost: [String] = []
      let fallback = fallbackFolder()
      let resolved = wanted.map { urls in
        urls.map { url -> URL in
          if reachable[url] == true { return url }
          lost.append(url.lastPathComponent)
          return fallback
        }
      }
      window.replaceTabs(
        with: snapshot.tabs, resolvedPaths: resolved, activeTabIndex: snapshot.activeTabIndex)
      if !lost.isEmpty {
        window.post(
          String(
            localized: "Couldn’t restore \(lost.joined(separator: ", ")). Showing Home instead."),
          level: .warning)
      }
    }
  }

  private static func reachability(
    of urls: [URL], probe: @escaping @Sendable (URL) async -> Bool
  ) async -> [URL: Bool] {
    await withTaskGroup(of: (URL, Bool).self) { group in
      for url in Set(urls) {
        group.addTask { (url, await probe(url)) }
      }
      var result: [URL: Bool] = [:]
      for await (url, reachable) in group { result[url] = reachable }
      return result
    }
  }
}
