import SwiftUI

/// The pieces `OcelotApp.init` connects, one concern per function.
extension OcelotApp {
  /// Folder sizes: one service for every pane. The cache database opens off
  /// the main actor; until then sizes live in memory only.
  @MainActor
  static func makeFolderSizes(
    panes: PaneRegistry, operations: OperationCenter, access: DiskAccessMonitor
  ) -> FolderSizeService {
    let folderSizes = FolderSizeService()
    folderSizes.onChange = { paths in
      for pane in panes.livePanes { pane.folderSizesDidChange(paths) }
    }
    folderSizes.isPaused = { operations.isRunning }
    let sizeSwitch = FolderSizeSwitch(
      sizes: folderSizes, access: access, userChoice: { AppSettings.backgroundFolderSizes })
    sizeSwitch.update()
    access.onChange = { _ in sizeSwitch.update() }
    operations.onStart = { folderSizes.interruptBackgroundWork() }
    // Settings writes the defaults directly; the switch takes effect at once.
    NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in
        sizeSwitch.update()
        if IconProvider.adoptIconModeIfChanged() {
          for pane in panes.livePanes { pane.iconsChanged() }
        }
      }
    }
    Task { @MainActor in await attachStore(to: folderSizes, panes: panes) }
    return folderSizes
  }

  /// Opens the size cache off the main actor, then watches the disk: changes
  /// anywhere (and those made while Ocelot was closed) keep the sizes honest.
  @MainActor
  private static func attachStore(to folderSizes: FolderSizeService, panes: PaneRegistry) async {
    let store = await Task.detached(priority: .utility) { () -> FolderSizeStore? in
      do {
        let store = try FolderSizeStore(fileURL: FolderSizeStore.defaultURL)
        try await store.clean()
        return store
      } catch {
        NSLog("FolderSizeStore: cache unavailable: %@", String(describing: error))
        return nil
      }
    }.value
    guard let store else { return }
    folderSizes.attach(store)
    let events = FileSystemEvents { batch in
      Task { @MainActor in
        folderSizes.handle(batch)
        panes.fileSystemChanged(batch)  // tags and other item metadata changed by other apps
      }
    }
    await folderSizes.watchFileSystem(
      with: events, excluding: [FolderSizeStore.defaultURL.deletingLastPathComponent().path])
  }

  /// Live panes showing an affected folder reload now; background tabs reload
  /// on activation. Changed folders also lose their cached sizes, and the
  /// module hears of it (its own lists may point at moved files).
  @MainActor
  static func installReloadOnFileChanges(
    undo: AppUndo, operations: OperationCenter, folderSizes: FolderSizeService,
    panes: PaneRegistry, proExtensions: ProExtensions, session: SessionCoordinator
  ) {
    undo.onDidRename = { old, new in
      session.favorites.follow(from: old, to: new)
      for window in session.orderedWindows { window.itemRenamed(from: old, to: new) }
    }
    undo.onDidApply = { dirs in
      // An undone icon change lives in extended attributes, not in the listing.
      IconProvider.forgetAll()
      for pane in panes.livePanes { pane.iconsChanged() }
      folderSizes.invalidate(dirs)
      panes.reloadLivePanes(showing: dirs)
      for window in session.orderedWindows {
        window.dropMadeNotices(where: undo.wasRemovedHere)
        window.sidebar?.relist(dirs)
      }
      proExtensions.filesDidChange()
      NotificationCenter.default.post(name: AppLifecycle.diskSpaceMayHaveChanged, object: nil)
    }
    operations.onDidChange = { dirs in
      folderSizes.invalidate(dirs)
      panes.reloadLivePanes(showing: dirs)
      proExtensions.filesDidChange()
      NotificationCenter.default.post(name: AppLifecycle.diskSpaceMayHaveChanged, object: nil)
    }
  }

  /// Plugin host: manifests are scanned by the caller, scripts only on first dispatch.
  @MainActor
  static func makePluginCatalog(
    session: SessionCoordinator, registry: CommandRegistry, panes: PaneRegistry
  ) -> PluginCatalog {
    let catalogBox = PluginCatalogBox()
    let hostServices = HostServices(
      notify: { notice in
        Task { @MainActor in session.notify(notice) }
      },
      openURL: { url in Task { @MainActor in WorkspaceService.open(url) } },
      log: { id, level, message in
        Task { @MainActor in catalogBox.catalog?.append(log: "[\(level)] \(message)", to: id) }
      },
      openInApp: { bundleID, folder in
        WorkspaceService.openFolder(folder, inAppWithBundleID: bundleID)
      })
    let catalog = PluginCatalog(services: hostServices, consentKey: KeychainConsentKey.source)
    catalogBox.catalog = catalog
    catalog.onChange = {
      registry.registerPluginCommands(from: catalog)
      // columns appear/disappear at once
      for pane in panes.livePanes { pane.refreshPluginColumns() }
    }
    // A plugin paused or disabled: something stopped working.
    catalog.onNotice = { session.notify($0, level: .warning) }
    catalog.onColumnValuesChanged = {
      for pane in panes.livePanes { pane.refreshPluginColumns() }
    }
    // A double-clicked .ocelotplugin: Install Plugin… shows it before anything is installed.
    OpenRequestDelegate.onOpenPlugins = { packages in
      catalog.requestInstall(packages)
      OpenRequestDelegate.openPluginsSettings?()
    }
    return catalog
  }

  /// Open and Reveal as the system hands them over (Services, Shortcuts, the
  /// dock, AppleScript): each folder in a window, the items selected.
  @MainActor
  static func installAppActions(session: SessionCoordinator, opener: WindowOpener) {
    let open: ([URL]) -> Void = { urls in
      session.reveal(urls) { opener.open($0, selecting: $1) }
    }
    let reveal: ([URL]) -> Void = { urls in
      session.revealSelected(urls) { opener.open($0, selecting: $1) }
    }
    let actions = AppActions(open: open, reveal: reveal, selection: { session.frontmostSelection })
    ShortcutsBridge.app = actions
    ServicesProvider.onOpen = open
    ServicesProvider.onReveal = reveal
    OpenRequestDelegate.onOpen = open
  }

  /// Quit: the delegate holds termination until this returns (a task started
  /// from willTerminate would never run — the process exits first).
  @MainActor
  static func installQuitHook(
    session: SessionCoordinator, catalog: PluginCatalog, folderSizes: FolderSizeService,
    folderViews: FolderViewSettings, archiveEdits: ArchiveEdits
  ) {
    OpenRequestDelegate.onTerminate = { [weak catalog] in
      session.save()
      // An archive update that runs is cancelled and removes what it wrote:
      // the old archive stays, and the next launch asks about the file again.
      archiveEdits.retire()
      catalog?.shutdownAll()
      await folderSizes.flushNow()
      await folderViews.finishWrites()
      // Last: it can take all the time there is, and it has been winding
      // down since `retire`.
      await archiveEdits.writingEnded()
    }
    OpenRequestDelegate.onQuitCancelled = { Task { await archiveEdits.quitCancelled() } }
  }

  /// Remote servers (WebDAV, S3): saved in the user's database, secrets in the Keychain.
  @MainActor
  static func makeServers(session: SessionCoordinator, undo: AppUndo) -> RemoteServers {
    let servers = RemoteServers(
      databaseURL: FolderViewStore.defaultURL, credentials: KeychainCredentialStore())
    servers.onFailure = { session.notify($0, level: .warning) }
    undo.installRemote(RemoteOperationsBridge(servers.providers))
    Task { await servers.load() }
    Task.detached(priority: .background) { RemoteCache().purge() }
    return servers
  }

  /// Files opened from a server in another app: saved changes are listed,
  /// uploaded on the user's word and never dropped. The folder of the copies
  /// is watched, and looked at again whenever the app comes forward (a save
  /// the watch missed is then found at the latest).
  @MainActor
  static func makeRemoteEdits(
    providers: ProviderRegistry, session: SessionCoordinator, opener: WindowOpener
  ) -> RemoteEdits {
    let edits = RemoteEdits(resolve: { (try? providers.require($0)) as? any RemoteEditingProvider })
    edits.present = { [weak opener] in
      opener?.showServerChanges()
      WindowService.requestAttention()
    }
    edits.notify = { session.notify($0, level: .info) }
    let events = FileSystemEvents(latency: serverFilesLatency) { [weak edits] _ in
      Task { @MainActor in await edits?.check() }
    }
    edits.store.prepareRoot()
    events.start(paths: [edits.store.root.path], since: nil, excluding: [])
    edits.watch = events
    NotificationCenter.default.addObserver(
      forName: AppLifecycle.didBecomeActive, object: nil, queue: .main
    ) { [weak edits] _ in
      Task { @MainActor in await edits?.check() }
    }
    Task { await edits.start() }
    return edits
  }

  /// Quit asks about work it would cut short before anything is closed.
  @MainActor
  static func installQuitQuestions(
    operations: OperationCenter, edits: RemoteEdits, opener: WindowOpener
  ) {
    OpenRequestDelegate.confirmQuit = { [weak operations, weak edits, weak opener] in
      let questions = QuitQuestions.pending(
        operations: operations, edits: edits, showServerChanges: { opener?.showServerChanges() })
      return QuitQuestions.quits(questions) { question in
        QuitConfirmation.quitsAnyway(
          title: question.title, message: question.message, stay: question.stay,
          quit: String(localized: "Quit Anyway"))
      }
    }
  }

  /// A save should be noticed while the user still looks at the app that made it.
  private static let serverFilesLatency: CFTimeInterval = 1

  /// Files opened from archives in other apps: the folder of their copies
  /// is watched, and looked at again whenever the app comes forward.
  @MainActor
  static func makeArchiveEdits(
    session: SessionCoordinator, operations: OperationCenter, panes: PaneRegistry
  ) -> ArchiveEdits {
    let edits = ArchiveEdits(prompts: archiveEditPrompts())
    edits.notify = { session.notify($0, level: .info) }
    edits.archiveChanged = { [weak panes] archive in panes?.reloadLivePanes(inside: archive) }
    edits.runVisibly = { [weak operations] title, work in
      await operations?.runArchiveUpdate(title: title, work)
    }
    let events = FileSystemEvents(latency: serverFilesLatency) { [weak edits] _ in
      Task { @MainActor in await edits?.check() }
    }
    edits.store.prepareRoot()
    events.start(paths: [edits.store.root.path], since: nil, excluding: [])
    edits.watch = events
    NotificationCenter.default.addObserver(
      forName: AppLifecycle.didBecomeActive, object: nil, queue: .main
    ) { [weak edits] _ in
      Task { @MainActor in await edits?.check() }
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didMountNotification, object: nil, queue: .main
    ) { [weak edits] _ in
      Task { @MainActor in await edits?.diskConnected() }
    }
    Task { await edits.start() }
    return edits
  }

  @MainActor
  private static func archiveEditPrompts() -> ArchiveEdits.Prompts {
    ArchiveEdits.Prompts(
      update: { question in
        await ChoiceAlert.ask(
          title: question.title, message: question.message,
          confirm: String(localized: "Update"), refuse: String(localized: "Don’t Update"))
      },
      save: { question in
        await ChoiceAlert.ask(
          title: question.title, message: question.message,
          confirm: String(localized: "Save"), refuse: String(localized: "Don’t Save"))
      },
      chooseFolder: { reason in
        await PanelService.chooseFolder(
          title: String(localized: "Save the Changed File"), prompt: String(localized: "Save"),
          startingAt: nil, message: reason)
      })
  }

  @MainActor
  static func makeProviders(servers: RemoteServers) -> ProviderRegistry {
    ProviderRegistry(
      [
        LocalFileSystemProvider(), ArchiveProvider(),
        PlaceProvider(
          recentDays: { AppSettings.recentDays },
          listServer: NetworkServerListing.lister(signIns: .shared, memory: .shared)),
      ] + servers.providers)
  }

  #if DEBUG
    /// Plugin hot reload and the QA probes, in development builds only.
    @MainActor
    static func armDebugTools(
      registry: CommandRegistry, panes: PaneRegistry, catalog: PluginCatalog
    ) {
      catalog.startWatching()
      QAProbes.arm(registry: registry, panes: panes)
      SandboxSelfTestProbe.arm()
      ShortcutsDocumentProbe.arm(registry: registry)
      ScriptingProbe.arm()
    }
  #endif
}

/// Breaks the catalog ↔ services reference cycle at construction time.
@MainActor
private final class PluginCatalogBox {
  weak var catalog: PluginCatalog?
}
