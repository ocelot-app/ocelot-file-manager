import SwiftUI

/// What a new window shows: a folder, optionally with items selected in it.
/// The token makes every request unique — `openWindow(value:)` brings an
/// existing window with an EQUAL value to the front instead of opening one.
struct WindowRequest: Codable, Hashable {
  var folder: URL
  var selection: Set<FileItem.ID> = []
  var token = UUID()
  /// A window nobody named a folder for (⌘N, the Dock icon): it may show the
  /// last session instead of Home. Optional, because macOS keeps the requests of
  /// open windows across launches, and those of older versions lack the key.
  var isUnspecified: Bool?

  static func unspecified(startingAt folder: URL) -> WindowRequest {
    WindowRequest(folder: folder, isUnspecified: true)
  }
}

/// Opens windows from non-view code: the registry handler calls `open`, which
/// OcelotApp fills in with its `openWindow` environment action.
@MainActor
final class WindowOpener {
  var openRequest: ((WindowRequest) -> Void)?
  var openWelcome: (() -> Void)?
  /// The list of server files with changes to upload. Asked for before the
  /// scene installed the action (a launch that finds such files), it opens
  /// as soon as the action is there.
  var openServerChanges: (() -> Void)? {
    didSet {
      guard serverChangesWanted, let openServerChanges else { return }
      serverChangesWanted = false
      openServerChanges()
    }
  }
  private var serverChangesWanted = false

  func showServerChanges() {
    guard let openServerChanges else {
      serverChangesWanted = true
      return
    }
    openServerChanges()
  }
  /// Set by a build that updates itself; without it "Check for Updates…"
  /// opens the releases page.
  var checkForUpdates: (() -> Void)?

  func open(_ folder: URL, selecting itemIDs: Set<FileItem.ID> = []) {
    openRequest?(WindowRequest(folder: folder, selection: itemIDs))
  }
}

/// Shared, app-wide services handed to every window.
struct AppServices {
  let providers: ProviderRegistry
  let undo: AppUndo
  let operations: OperationCenter
  let panes: PaneRegistry
  let windowOpener: WindowOpener
  let session: SessionCoordinator
  let plugins: PluginCatalog
  let folderSizes: FolderSizeService
  let folderViews: FolderViewSettings
  let servers: RemoteServers
  let assistantAccess: AIAssistantAccess
  let diskAccess: DiskAccessMonitor
  let welcome: WelcomeGate
  let remoteEdits: RemoteEdits
  let archiveEdits: ArchiveEdits

  @MainActor
  func makePane(at url: URL) -> PaneModel {
    let pane = PaneModel(providers: providers, undo: undo, operations: operations, startURL: url)
    pane.plugins = plugins
    pane.folderSizes = folderSizes
    pane.folderViews = folderViews
    pane.remoteEdits = remoteEdits
    pane.archiveEdits = archiveEdits
    panes.register(pane)
    return pane
  }
}

/// One instance per window: owns the window's tabs and sidebar tree.
struct WindowRootView: View {
  let services: AppServices
  let startURL: URL
  /// The request's token: a script that asked for this window finds it by this id.
  var windowID = UUID()
  /// Selected once the first listing has landed (Open in New Window from search results).
  var initialSelection: Set<FileItem.ID> = []
  /// No folder was asked for (`WindowRequest.isUnspecified`).
  var isUnspecified = false
  // Created lazily: `@State(initialValue:)` in an init re-runs on every
  // re-evaluation of the WindowGroup closure, which built extra WindowStates —
  // each starting a full directory load.
  @State private var window: WindowState?
  @State private var sidebar: SidebarModel?
  @Environment(\.controlActiveState) private var activeState
  @Environment(ProExtensions.self) private var proExtensions

  var body: some View {
    Group {
      if let window, let sidebar {
        ContentView(window: window, sidebar: sidebar)
          .environment(services.diskAccess)
          .focusedSceneValue(\.windowState, window)
          .background(
            HostWindowReader { [weak window] host in
              guard let window else { return }
              WindowService.noteFileWindow(host)
              window.closeHostWindow = { [weak host] in host?.performClose(nil) }
              window.focusHostWindow = { [weak host] in host?.makeKeyAndOrderFront(nil) }
              // Weak: the window holds the observers, they must not hold the window.
              window.sheetObservers = SheetObserver.observe(host) { [weak window] covered in
                window?.isUnderSheet = covered
              }
              window.occlusionObserver = OcclusionObserver.observe(host) { [weak window] visible in
                window?.setOccluded(!visible)
              }
            })
      } else {
        Color.clear
      }
    }
    .onAppear {
      if let window {
        services.session.windowReappeared(window)
        return
      }
      let sidebar = SidebarModel(
        registry: services.providers, favorites: services.session.favorites)
      let window = WindowState(id: windowID, startURL: startURL) { services.makePane(at: $0) }
      window.sidebar = sidebar
      window.paneArrangement = proExtensions.paneArrangement
      self.sidebar = sidebar
      self.window = window
      services.session.register(window)
      if !initialSelection.isEmpty { window.activePane.selectWhenListed(initialSelection) }
      if startURL == StandardLocations.home {
        services.session.restoreIfNeeded(into: window, isUnspecified: isUnspecified)
      }
    }
    .task {
      // A probe run drives the window itself: no welcome window in front of it.
      guard DebugProbes.startPath == nil else { return }
      await services.welcome.showIfDue { window?.welcomePresented = true }
    }
    .onDisappear {
      guard let window else { return }
      services.session.windowDisappeared(window)
    }
    .onChange(of: activeState, initial: true) { _, state in window?.setKey(state == .key) }
    .onChange(of: activeState) { _, state in
      if state == .key, let window { services.session.windowBecameKey(window) }
    }
  }
}
