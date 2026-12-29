import SwiftUI

@main
struct OcelotApp: App {
  @NSApplicationDelegateAdaptor(OpenRequestDelegate.self) private var openRequests
  @State private var registry: CommandRegistry
  @State private var undo: AppUndo
  @State private var plugins: PluginCatalog
  @State private var proExtensions: ProExtensions
  private let services: AppServices
  #if OCELOT_SELF_UPDATE
    /// Nil in a build without a signing key for updates.
    @State private var updates: UpdateModel?
  #endif

  init() {
    let undo = AppUndo(operations: FileOperations(defaultApps: SystemDefaultApps()))
    let operations = OperationCenter(undo: undo)
    let panes = PaneRegistry()
    let opener = WindowOpener()
    let session = SessionCoordinator()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: undo, windowOpener: opener)
    // The closed Pro module fills the core's seams when it is part of the
    // build; this is the core's only mention of it.
    let proExtensions = ProExtensions()
    proExtensions.storage = session
    Self.installAppActions(session: session, opener: opener)
    #if OCELOT_PRO
      OcelotProModule().install(into: proExtensions, registry: registry)
    #endif
    registry.registerFavoritesImport(into: session.favorites)
    AppLifecycle.startVolumeObservation()
    let diskAccess = DiskAccessMonitor()
    let folderSizes = Self.makeFolderSizes(
      panes: panes, operations: operations, access: diskAccess)
    Task { await diskAccess.refresh() }
    let folderViews = FolderViewSettings(databaseURL: FolderViewStore.defaultURL)
    folderViews.panes = { panes.allPanes }
    Self.installReloadOnFileChanges(
      undo: undo, operations: operations, folderSizes: folderSizes, panes: panes,
      proExtensions: proExtensions, session: session)
    undo.onNotice = { text in session.frontmostWindow?.post(text, level: .info) }
    let catalog = Self.makePluginCatalog(session: session, registry: registry, panes: panes)
    ScriptingContext.install(session: session, opener: opener)
    let assistantAccess = AIAssistantAccess(
      store: AutomationAccessStore(dataFolder: PersistenceService.dataFolderURL))
    AutomationEndpoint.shared.install(access: assistantAccess.store)  // the MCP helper's event
    TextEditingService.routeShortcutsToText()  // ⌘C and the rest reach text fields
    let archiveEdits = Self.makeArchiveEdits(session: session, operations: operations, panes: panes)
    Self.installQuitHook(
      session: session, catalog: catalog, folderSizes: folderSizes, folderViews: folderViews,
      archiveEdits: archiveEdits)
    // The Keychain may ask for the consent key: never on the main actor.
    Task {
      await catalog.loadConsentKey()
      catalog.scan()
    }
    TemplateLibrary.shared.refresh()  // New ▸ Templates lists what the folder holds
    // Extraction leftovers from earlier runs go first (temp folder, > 1 day).
    Task.detached(priority: .background) { ArchiveMaterializer().purge() }
    // Hidden partial copies a crash left beside their targets (StagingLedger).
    StagingLedger.folder = StagingLedger.defaultFolder
    Task.detached(priority: .background) { await StagingLedger.sweep() }
    CloudDrive.listsAppFolders = AppSettings.cloudAppFolders
    let servers = Self.makeServers(session: session, undo: undo)
    let providers = Self.makeProviders(servers: servers)
    let remoteEdits = Self.makeRemoteEdits(providers: providers, session: session, opener: opener)
    Self.installQuitQuestions(operations: operations, edits: remoteEdits, opener: opener)
    services = AppServices(
      providers: providers,
      undo: undo, operations: operations, panes: panes, windowOpener: opener,
      session: session, plugins: catalog, folderSizes: folderSizes,
      folderViews: folderViews, servers: servers, assistantAccess: assistantAccess,
      diskAccess: diskAccess, welcome: WelcomeGate(access: diskAccess),
      remoteEdits: remoteEdits,
      archiveEdits: archiveEdits)
    #if DEBUG
      Self.armDebugTools(registry: registry, panes: panes, catalog: catalog)
    #endif
    #if OCELOT_SELF_UPDATE
      let updates = UpdateSetup.makeModel(
        channel: proExtensions.updateChannel, operations: operations)
      if let updates {
        opener.checkForUpdates = { updates.checkNow() }
        Task {
          if let text = await updates.noteLaunch() { session.notifyOnceWindowOpens(text) }
        }
        updates.startSchedule()
      }
      _updates = State(initialValue: updates)
    #endif
    _undo = State(initialValue: undo)
    _registry = State(initialValue: registry)
    _plugins = State(initialValue: catalog)
    _proExtensions = State(initialValue: proExtensions)
  }

  /// `openWindow` exists only inside a scene body, and non-view code needs it
  /// before any window exists (launch fallback, folders handed over at launch).
  /// Installing it from `body` is the one place that is guaranteed early enough.
  @MainActor
  private func installWindowActions(_ open: OpenWindowAction, settings: OpenSettingsAction) {
    OpenRequestDelegate.openHomeWindow = {
      open(value: WindowRequest.unspecified(startingAt: Self.defaultStartURL))
    }
    OpenRequestDelegate.openPluginsSettings = {
      UserDefaults.standard.set(
        SettingsView.SettingsTab.plugins.rawValue, forKey: AppSettings.Key.settingsTab)
      settings()
    }
    services.windowOpener.openRequest = { request in open(value: request) }
    // Assigned once: the setter opens the window a launch already asked for.
    if services.windowOpener.openServerChanges == nil {
      services.windowOpener.openServerChanges = { open(id: RemoteEditsView.windowID) }
    }
    #if OCELOT_SELF_UPDATE
      updates?.presentWindow = { open(id: UpdateView.windowID) }
      #if DEBUG
        if let updates { UpdateProbe.armWindowRun(model: updates) }
      #endif
    #endif
    // Help ▸ Welcome to Ocelot: a sheet on the front window, or on a new one.
    services.windowOpener.openWelcome = { [services] in
      if let window = services.session.frontmostWindow {
        window.welcomePresented = true
      } else {
        services.welcome.showOnNextWindow()
        OpenRequestDelegate.openHomeWindow?()
      }
    }
  }

  /// `-OcelotStartPath` (DEBUG) beats Home for the first window and for the
  /// scene's restored value, so headless probes hook the pane they expect.
  private static var defaultStartURL: URL { DebugProbes.startPath ?? StandardLocations.home }

  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some Scene {
    let _ = installWindowActions(openWindow, settings: openSettings)
    // ⌘N → the default request: Home, or the last session when no window is
    // open. "Open in New Window" passes the folder.
    WindowGroup(for: WindowRequest.self) { $request in
      WindowRootView(
        services: services, startURL: DebugProbes.startPath ?? request.folder,
        windowID: request.token, initialSelection: request.selection,
        isUnspecified: request.isUnspecified ?? false
      )
      .environment(registry)
      .environment(plugins)
      .environment(proExtensions)
      .environment(services.servers)
    } defaultValue: {
      WindowRequest.unspecified(startingAt: Self.defaultStartURL)
    }
    .commands {
      AppCommands(registry: registry, undo: undo)
    }
    // The breadcrumb already shows the folder; the title would only take toolbar width.
    .windowToolbarStyle(.unified(showsTitle: false))

    #if OCELOT_SELF_UPDATE
      Window("Software Update", id: UpdateView.windowID) {
        if let updates { UpdateView().environment(updates) }
      }
      .windowResizability(.contentSize)
      .commandsRemoved()  // the app menu opens it
    #endif

    Window("Changes to Upload", id: RemoteEditsView.windowID) {
      RemoteEditsView().environment(services.remoteEdits)
    }
    .windowResizability(.contentSize)
    .commandsRemoved()  // Window ▸ Changes to Upload opens it

    Window("Full Disk Access", id: AccessGuideView.windowID) {
      AccessGuideView()
        .environment(services.diskAccess)
        .background(HostWindowReader { AccessGuidePlacement.float($0) })
    }
    .windowResizability(.contentSize)
    .commandsRemoved()  // the Grant buttons open it

    Settings {
      SettingsView()
        .environment(plugins)
        .environment(services.folderViews)
        .environment(services.session.favorites)
        .environment(services.assistantAccess)
        .environment(services.diskAccess)
        #if OCELOT_SELF_UPDATE
          .environment(updates)
        #endif
    }
  }
}
