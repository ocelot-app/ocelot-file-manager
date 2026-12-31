import Foundation

/// What AppleScript and the MCP helper reach (the dictionary is
/// Resources/Ocelot.sdef): the browser windows of the session, through the
/// same WindowState / TabState / PaneModel paths the menus use. Everything
/// handed in is outside input: only files on disk, lists capped, existence
/// checked off the main actor where a command can wait for it.
@MainActor
enum ScriptingContext {
  /// Items one command accepts at most: a script must not make Ocelot select
  /// or reveal hundreds of thousands of items at once.
  static let maxItems = 1_000
  /// How long `make new Finder window` waits for SwiftUI to open the window
  /// (tests shorten it).
  static var windowOpenTimeout: Duration = .seconds(5)

  private(set) static weak var session: SessionCoordinator?
  private(set) static weak var opener: WindowOpener?

  static func install(session: SessionCoordinator, opener: WindowOpener) {
    self.session = session
    self.opener = opener
  }

  /// Browser windows, the one the user worked in last first.
  static var windows: [WindowState] { session?.orderedWindows ?? [] }
  static var frontPane: PaneModel? { windows.first?.activePane }

  /// A pane that shows `folder` with its listing complete and up to date:
  /// scripts read items from it instead of the disk.
  static func loadedPane(showing folder: URL) -> PaneModel? {
    let wanted = folder.standardizedFileURL
    for window in windows {
      for tab in window.tabs {
        for pane in tab.panes
        where isComplete(pane) && pane.currentURL.standardizedFileURL == wanted {
          return pane
        }
      }
    }
    return nil
  }

  /// A pane in a background tab watches nothing: its listing is as old as
  /// the last look at the tab.
  private static func isComplete(_ pane: PaneModel) -> Bool {
    pane.isLive && !pane.needsReload && !pane.pacer.hasUnlistedChanges
      && !pane.isLoading && pane.loadError == nil && !pane.showsSearchResults
  }

  /// The folder a pane shows as a script item; nil for servers, archives and lists.
  static func folderItem(of pane: PaneModel) -> ScriptableContainer? {
    guard pane.currentURL.isFileURL, !pane.isPlaceView else { return nil }
    return ScriptableItem.folder(pane.currentURL)
  }

  /// The selected items of the front window's active pane.
  static var selection: [ScriptableItem] {
    guard let pane = frontPane else { return [] }
    return pane.selectedItems.filter(\.url.isFileURL).map(ScriptableItem.make)
  }

  /// Where new items would go: the front window's folder, else the Desktop.
  static var insertionLocation: ScriptableContainer {
    if let pane = frontPane, let folder = folderItem(of: pane) { return folder }
    return ScriptableItem.folder(StandardLocations.desktop ?? StandardLocations.home)
  }

  // MARK: Commands

  /// `set target of …`: one folder on disk. A file is refused; a folder that
  /// is gone shows the pane's "no longer exists" state, as a typed path does.
  static func setTarget(of pane: PaneModel, to value: Any?) {
    do {
      guard let folder = try folderURL(value) else {
        throw Failure.badInput(String(localized: "The target must be a folder."))
      }
      pane.navigate(to: folder)
    } catch {
      NSScriptCommand.current()?.setScriptError(error)
    }
  }

  /// One folder from a script value; nil when the value names nothing.
  static func folderURL(_ value: Any?) throws -> URL? {
    let urls = try ScriptValue.fileURLs(value)
    guard urls.count <= 1 else {
      throw Failure.badInput(String(localized: "Name one folder, not a list."))
    }
    guard let folder = urls.first else { return nil }
    if let item = try ScriptableItem.read(folder), !item.isFolder {
      throw Failure.badInput(String(localized: "\(folder.path) is a file, not a folder."))
    }
    return folder
  }

  /// `open`: folders open as tabs, files are shown selected in their folder,
  /// as when other apps hand items to Ocelot. Nothing is launched.
  static func open(_ urls: [URL]) throws {
    guard let session, let opener else { throw Failure.notReady }
    session.reveal(urls) { opener.open($0, selecting: $1) }
  }

  /// `reveal`: the items selected in their folder, in a new tab (as "Reveal in Ocelot").
  static func reveal(_ urls: [URL]) async throws {
    guard !urls.isEmpty else { return }
    let gone = try await missing(urls)
    guard gone.isEmpty else { throw Failure.noSuchItems(gone.map(\.path)) }
    guard let session, let opener else { throw Failure.notReady }
    session.revealSelected(urls) { opener.open($0, selecting: $1) }
  }

  /// `select`: items of the folder the front window's active pane shows.
  static func select(_ urls: [URL]) throws {
    guard let pane = frontPane else {
      throw Failure.nothingToActOn(String(localized: "No Ocelot window is open."))
    }
    let ids = urls.map(\.path)
    let absent = ids.filter { pane.item(withID: $0) == nil }
    guard absent.isEmpty else { throw Failure.notInFrontWindow(absent) }
    pane.selection = Set(ids)
  }

  /// `make new Finder window to …`: a window at the folder, once SwiftUI opened it.
  static func makeWindow(at folder: URL) async throws -> WindowState {
    guard let session, let opener else { throw Failure.notReady }
    let request = WindowRequest(folder: folder)
    opener.openRequest?(request)
    guard let window = await session.window(withID: request.token, within: windowOpenTimeout)
    else {
      throw Failure.nothingToActOn(String(localized: "The new window did not open in time."))
    }
    return window
  }

  /// The paths among `urls` that do not exist. A stat each, off the main
  /// actor, and within the stat budget: a dead share must not leave a
  /// script (or the MCP helper) waiting for good.
  static func missing(_ urls: [URL]) async throws -> [URL] {
    try await NetworkIO.run(timeout: NetworkIO.statTimeout, path: urls.first?.path ?? "") {
      urls.filter { !FSIdentity.exists($0) }
    }
  }
}
