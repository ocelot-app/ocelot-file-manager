import Foundation
import Observation

/// One browsing pane: current folder, its sorted listing, selection, history.
/// All file access goes through the ProviderRegistry — never FileManager.
///
/// This file holds the pane's STATE. Behaviour lives in one
/// extension file per concern (same module, so they share the stored
/// properties declared here; state those files write has an internal setter):
/// - PaneModel+Loading.swift        the mutation gate, loading a listing, load errors
/// - PaneModel+Navigation.swift     history, Up, reloads, the active pane
/// - PaneModel+Sorting.swift        re-sorting off the main actor
/// - PaneModel+Opening.swift        opening items, links first
/// - PaneModel+ViewMode.swift       view mode and icon size
/// - PaneModel+Favorites.swift      the current folder in Favorites
/// - PaneModel+Search.swift         search session (walk + Spotlight)
/// - PaneModel+Watching.swift       watcher chain, network polling, relocation
/// - PaneModel+PluginColumns.swift  plugin column values and badges
/// - PaneModel+Input.swift          grid/gallery clicks, rename arbitration
/// - PaneModel+Mutations.swift      rename, trash, clipboard, tags, drop
/// - PaneModel+BatchRename.swift    Rename with several items selected
/// - PaneModel+FolderSizes.swift    folder sizes from the FolderSizeService
/// - PaneModel+Links.swift          symbolic links and aliases
/// - PaneModel+Permissions.swift    permissions, flags, Lock/Unlock, locked-item pre-flight
/// - PaneModel+Columns.swift        the list's columns: layout changes, Permissions modes
/// - PaneModel+FolderView.swift     every folder's own view, sort and columns
/// - PaneAttachment.swift           what a module attaches: listing filter, badges, a bar
/// - PaneModel+DebugProbes.swift    headless probes (DEBUG only)
@MainActor
@Observable
final class PaneModel {
  // MARK: Timing

  /// Keystrokes closer than this restart the search once, not per character.
  static let searchDebounce: Duration = .milliseconds(150)
  /// A load waiting longer than this flags the volume as slow.
  nonisolated static let slowThreshold: Duration = .milliseconds(1500)
  nonisolated static let maxSearchResults = 2_000

  // MARK: Wiring

  let providers: ProviderRegistry
  let undo: AppUndo
  let operations: OperationCenter
  let id = UUID()
  /// The window hosting this pane (set by WindowState); used by tab commands.
  weak var window: WindowState?
  /// Plugin catalog (set by AppServices); columns and badges come from here.
  weak var plugins: PluginCatalog?
  /// Folder sizes (set by AppServices); nil in panes without one — sizes stay "—".
  weak var folderSizes: FolderSizeService?
  /// Files opened from a server in another app (set by AppServices); without
  /// it Open hands out a plain download.
  @ObservationIgnored weak var remoteEdits: RemoteEdits?
  /// Files opened from an archive in another app (set by AppServices);
  /// without it Open hands out the extracted file, and a save is not seen.
  @ObservationIgnored weak var archiveEdits: ArchiveEdits?
  /// Keeps folders on network volumes fresh, one watch per folder (shared by every pane).
  @ObservationIgnored var networkRefresher = NetworkRefresher.shared
  /// New ▸ Templates; tests hand in one on a temp folder.
  @ObservationIgnored var templates: TemplateLibrary = .shared

  // MARK: Listing

  var currentURL: URL
  var history: NavigationHistory
  /// Everything the provider listed, unsorted; `items` is the sorted view of it (or of the search results).
  var rawItems: [FileItem] = []
  /// Sorted listing — sorting happens here when inputs change, never in `body`.
  var items: [FileItem] = [] {
    didSet {
      itemsVersion &+= 1
      // Listings arrive uniqued; a repeat from elsewhere must not trap here.
      rowIndexByID = Dictionary(
        items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
  }
  /// Bumped on every `items` assignment; views compare this instead of 30k elements.
  private(set) var itemsVersion = 0
  @ObservationIgnored private var rowIndexByID: [FileItem.ID: Int] = [:]
  /// Set while a folder's view is applied before its listing: the sort it
  /// brings would re-sort the PREVIOUS folder's items, and the listing that
  /// follows sorts anyway.
  @ObservationIgnored var resortDeferred = false
  var sortSpec = SortSpec(dirsFirst: AppSettings.foldersFirst) {
    didSet { if sortSpec != oldValue { resort() } }
  }
  var includeHidden = AppSettings.showHidden {
    didSet { if includeHidden != oldValue { reload() } }
  }
  var isLoading = false
  /// The location `items` belong to; differs from `currentURL` while a new
  /// location is being read.
  @ObservationIgnored var listedURL: URL?
  @ObservationIgnored var staleListingTask: Task<Void, Never>?
  var loadError: LoadError?
  var directoryWritable = false
  /// Free space on the current folder's volume — shown only at a volume root.
  var freeSpace: Int64?
  var totalSpace: Int64?
  var isVolumeRoot = false
  /// Bumped when icons and thumbnails must be drawn again (⌘R, a custom
  /// icon or the icon setting changed). Not a guard against late results:
  /// those counters are the `…Generation`s.
  var iconRevision = 0
  /// Cut, Copy and Paste go here: the app's pasteboard service, a private one in tests.
  @ObservationIgnored var clipboard = PasteboardService.shared
  var loadGeneration = 0
  var resortGeneration = 0
  var tagBackfillTask: Task<Void, Never>?
  var slowTask: Task<Void, Never>?
  /// A load has been waiting on the server for longer than `slowThreshold`.
  var isSlowVolume = false

  // MARK: Selection

  /// Any user-driven selection change (table/grid click) makes this pane active.
  var selection: Set<FileItem.ID> = [] {
    didSet {
      guard selection != oldValue else { return }
      DebugProbes.mark("selection didSet")
      if !suppressActivation { becomeActive() }
      quickLookFollowSelection()
    }
  }
  var suppressActivation = false
  /// Item currently showing the inline rename field.
  var renamingID: FileItem.ID?
  /// Pending "slow second click on the name" rename; a double-click cancels it.
  var slowClickRenameTask: Task<Void, Never>?
  /// How long a click on a selected name waits for a second click before it
  /// renames: the user's double-click speed. Tests pass a short one.
  @ObservationIgnored var slowClickInterval: () -> TimeInterval = { InputState.doubleClickInterval }
  /// The keys held and the click count of the event being handled. Tests pass
  /// `.plain`: the keyboard is the machine's, so a key held while they run
  /// would otherwise change what a click does.
  @ObservationIgnored var input: () -> InputSnapshot = { .current }
  /// Which folders are on the dragged items' disk; a test answers for the disk.
  @ObservationIgnored var dropVolumes = DropVolumes.shared
  /// What the last press on a grid or filmstrip cell did, for the click that ends it.
  @ObservationIgnored var cellPress: CellPress?
  /// The run Shift+arrows grow in the grid and the filmstrip (the list's table keeps its own).
  @ObservationIgnored var selectionRun: SelectionRun?

  // MARK: View

  var viewMode: ViewMode = .list
  var iconSide: CGFloat = ViewMode.gridMedium.defaultIconSide
  var isEditingPath = false {
    didSet { if isEditingPath { becomeActive() } }
  }
  /// True while a text field inside the pane owns the keyboard.
  var isEditingInspector = false
  /// What the Quick Look panel shows; nil while it is closed (PaneModel+QuickLook).
  var quickLookItems: [URL]?
  /// Bumped on every open and close, so a late extraction cannot reopen the panel.
  var quickLookGeneration = 0
  var alertMessage: String? {
    didSet { alertIsNotice = false }
  }
  /// The alert tells of something that happened, not of a failure.
  private(set) var alertIsNotice = false
  func showNotice(_ text: String) {
    alertMessage = text
    alertIsNotice = true
  }
  /// Sign-ins of the file servers this pane lists (PaneModel+NetworkServers).
  @ObservationIgnored var networkSignIns: NetworkSignIns = .shared
  /// Connect As… is open over a server's shares.
  var networkSignInShown = false
  /// How the shown shares were reached (Guest, an account), for the bar above
  /// them; copied from the sign-ins on every listing, so the bar follows it.
  var networkConnection: NetworkConnectedAs?
  /// Mounts a server's share; tests pass their own.
  @ObservationIgnored var shareMounter:
    (URL, NetworkSignIn) async -> Result<[URL], NetworkMountService.MountError> = {
      await NetworkMountService.mount($0, signIn: $1)
    }
  /// Items being made local for an action, shown in the status bar.
  var localCopyProgress: LocalCopyProgress?
  var passwordPrompt: PasswordPrompt?
  /// A broken link was opened (PaneModel+Links).
  var brokenLink: BrokenLinkPrompt?
  /// "Edit Link Target…" sheet.
  var linkTargetEdit: LinkTargetEdit?
  /// The Batch Rename sheet (PaneModel+BatchRename). A sheet that closes
  /// stops the preview it may still be planning.
  var batchRename: BatchRenameModel? {
    didSet { if oldValue !== batchRename { oldValue?.retire() } }
  }
  /// A sheet a module (Pro) shows over this pane; the core names none of them.
  var moduleSheet: ModuleSheet?
  /// Locked items in the way of a rename, move or deletion (PaneModel+Permissions).
  var lockedItemsPrompt: LockedItemsPrompt?
  /// Bumped after every permission change: the Info panel re-reads what it shows.
  var permissionsVersion = 0
  /// Items awaiting the "delete permanently?" confirmation (nil = no dialog).
  var pendingPermanentDelete: [FileItem]?
  /// What that question showed, fingerprinted when it was asked (PaneModel+Trash).
  @ObservationIgnored var pendingDeleteCheck: Task<DeletionCheck, Never>?
  /// Items Delete is about to move to the Trash, while the user is asked.
  var pendingTrash: [FileItem]?
  /// The items of the open question come from a row of the sidebar tree, not
  /// from this pane's listing (PaneModel+Trash).
  @ObservationIgnored var pendingFromTree = false
  /// The folder whose same-looking server names were reported already (PaneModel+Loading).
  @ObservationIgnored var sameLookingNamesNoted: URL?
  /// Whether Delete asks first (Settings ▸ General); injected so tests never read the user's.
  @ObservationIgnored var asksBeforeTrash: () -> Bool = { AppSettings.confirmTrash }
  var pendingDeleteMessage = String(localized: "This cannot be undone.")
  /// A change to files started here is running (`performMutation`); the next
  /// one waits. Loading a folder is `isLoading`, not this.
  var isMutating = false

  // MARK: Live / watching (PaneModel+Watching)

  /// Live = visible tab: owns a watcher. Background panes drop it and reload on activation.
  var isLive = true
  var needsReload = false
  var watcher: DirectoryPathWatcher?
  /// Inode handles for the current folder and each ancestor (nearest first),
  /// so a rename anywhere up the chain can be followed instead of guessed.
  /// Built off the main actor (a bookmark per level reads the disk); a
  /// relocation awaits it.
  var references: Task<[FileReference], Never>?
  /// Set by `retire()`: a task still running for the closed pane (a mutation,
  /// a watcher reload) must not start a listing or plugin calls nobody cancels.
  @ObservationIgnored var isRetired = false
  /// Quick Look's extraction or download for an item in an archive or on a server.
  @ObservationIgnored var quickLookTask: Task<Void, Never>?
  /// Tags extraction progress so a late update from a finished run is dropped.
  @ObservationIgnored var localCopyGeneration = 0
  @ObservationIgnored let pacer = ReloadPacer()
  var reloadDeferredByRename = false
  @ObservationIgnored var resortDeferredByRename = false
  /// Current folder lives on a network file system: listings run with a
  /// timeout, no kqueue watcher (SMB/AFP deliver no events), polling instead.
  var isNetworkVolume = false
  var pollInFlight = false
  /// Consecutive relocations without a successful load; bails to Home when exceeded.
  var relocationStreak = 0

  // MARK: Search (PaneModel+Search)

  var searchText = "" {
    didSet { if searchText != oldValue { searchTextChanged() } }
  }
  var searchFilters = SearchQuery() {
    didSet { if searchFilters != oldValue, showsSearchResults { restartSearch(debounce: false) } }
  }
  var resultGrouping: ResultGrouping = .none
  var searchHits = SearchHits()
  var searchResults: [FileItem] { searchHits.items }
  /// Entries examined so far by the running search (progress for long walks).
  var searchScanned = 0
  /// The search in "Everything" went through names alone: no text index here.
  var searchSkippedContents = false
  var isSearchRunning = false
  var searchCapped = false
  /// Bound to the native toolbar search field (`.searchable(isPresented:)`):
  /// ⌘F sets it, Escape in an empty field clears it.
  var isSearchFieldPresented = false {
    didSet { isEditingSearch = isSearchFieldPresented }
  }
  private(set) var isEditingSearch = false
  var searchTask: Task<Void, Never>?
  var searchGeneration = 0
  /// Set while navigation clears the search text: the old folder must not be re-sorted.
  var isLeavingSearchForNavigation = false

  // MARK: Plugin columns (PaneModel+PluginColumns)

  /// path → value per column; cells render .empty and fill in when values land.
  var pluginColumnValues: [ColumnID: [String: ColumnValue]] = [:]
  /// Sorting by a plugin column sorts the cached snapshot (missing values last).
  var pluginSort: (column: ColumnID, ascending: Bool)? {
    didSet { resort() }
  }
  var columnTasks: [ColumnID: Task<Void, Never>] = [:]
  var columnGeneration = 0
  /// Plugin columns the last refresh asked values for (the visible ones).
  var requestedPluginColumns: Set<ColumnID> = []

  // MARK: Columns (PaneModel+Columns)

  /// The current folder's columns (each folder has its own).
  @ObservationIgnored let columnLayout = ColumnLayout()
  /// What the current listing read (modes or not), to know when a layout change needs a re-list.
  @ObservationIgnored var lastListingOptions = ListingOptions()

  // MARK: Folder views (PaneModel+FolderView)

  /// Every folder's view (set by AppServices); nil: the pane keeps one view everywhere.
  @ObservationIgnored weak var folderViews: FolderViewSettings?
  /// The folder whose view the pane shows now; nil until the first one is applied.
  @ObservationIgnored var appliedFolderKey: String?
  /// The current folder keeps its own view (Reset This Folder to Default is possible).
  var hasOwnFolderView = false
  /// Bumped whenever a folder's view is applied: the list lays out its column widths again.
  var folderViewRevision = 0
  /// "Apply to All Folders…" waits for the user's answer.
  var confirmingApplyToAllFolders = false

  // MARK: Folder sizes (PaneModel+FolderSizes), module attachment

  /// Bumped when a folder size in this listing starts or lands; the list view redraws the Size column.
  var folderSizeTick = 0
  /// Properties measure under their own owner id: closing them cancels only their walk.
  let propertiesSizeOwner = UUID()
  var sizeResortTask: Task<Void, Never>?
  /// What a module attached to this pane (PaneAttachment): the listing,
  /// badges and the bar above the list follow it.
  var attachment: (any PaneAttachment)? {
    didSet {
      guard attachment !== oldValue else { return }
      resort()
    }
  }

  // MARK: Init

  init(providers: ProviderRegistry, undo: AppUndo, operations: OperationCenter, startURL: URL) {
    self.providers = providers
    self.undo = undo
    self.operations = operations
    let start = startURL.standardizedFileURL
    self.currentURL = start
    self.history = NavigationHistory(current: start)
    load()
    #if DEBUG
      Self.installDebugProbes(on: self, startURL: startURL)
    #endif
  }

  /// A pane that left the hierarchy for good (tab closed, layout shrunk): every
  /// task is cancelled so a running search or poll cannot keep it alive.
  func retire() {
    isRetired = true
    setLive(false)
    cancelLockedItemsPrompt()
    batchRename = nil
    dropFolderSizeRequests()
    stopMeasuringForProperties()
    attachment?.paneRetired(self)
    if showsSearchResults { leaveSearch() }
    searchGeneration += 1
    loadGeneration += 1
    columnGeneration &+= 1
    resortGeneration &+= 1
    for task in [
      searchTask, tagBackfillTask, slowTask, staleListingTask, slowClickRenameTask, quickLookTask,
    ] {
      task?.cancel()
    }
    references?.cancel()
    references = nil
    quickLookTask = nil
    for task in columnTasks.values { task.cancel() }
    columnTasks = [:]
    searchTask = nil
    tagBackfillTask = nil
    slowTask = nil
    slowClickRenameTask = nil
  }

  // MARK: Derived

  /// O(selection) — menus call this dozens of times per update, so it never
  /// filters the whole listing.
  var selectedItems: [FileItem] { items(for: selection) }
  var selectedURLs: [URL] { selectedItems.map(\.url) }
  /// Listed items with these ids, in listing order. O(ids), never a scan of the listing.
  func items(for ids: Set<FileItem.ID>) -> [FileItem] {
    ids.compactMap { rowIndexByID[$0] }.sorted().map { items[$0] }
  }
  func item(withID id: FileItem.ID) -> FileItem? {
    rowIndexByID[id].map { items[$0] }
  }
  func index(of id: FileItem.ID) -> Int? { rowIndexByID[id] }
  /// Text is typed for this pane anywhere, the window's search field
  /// included: keys belong to the text.
  var isEditingText: Bool { isEditingField || isEditingSearch }
  /// A name, the path or a tag is being typed, or the rename sheet is open:
  /// file commands wait for it. An open search field is no reason to wait:
  /// its results are there to be acted on.
  var isEditingField: Bool {
    renamingID != nil || isEditingPath || isEditingInspector || batchRename != nil
      || window?.sidebar?.renaming != nil
  }
  /// Search results grouped by folder: a SwiftUI list in place of the view mode.
  var showsGroupedResults: Bool { showsSearchResults && resultGrouping != .none }
  /// Grouped results have no name field: a rename started there would leave
  /// `renamingID` set with nothing to end it — and `isEditingText` would
  /// disable Delete, Return and the arrows until the window closed.
  var hasInlineRenameField: Bool { !showsGroupedResults }
  /// Rename and delete are offered where the items lie in a folder that
  /// takes changes: on a disk or on a server. An archive is read-only, and a
  /// server's list of shares or buckets is not a folder. The menus, the keys
  /// and the slow second click on a name all go by this one rule.
  var renamesAndDeletesItems: Bool {
    !isInsideArchive && !isNetworkServerView
      && providers.resolve(currentURL)?.changesItems(in: currentURL) != false
  }
  var canGoBack: Bool { history.canGoBack }
  var canGoForward: Bool { history.canGoForward }
  var canGoUp: Bool { parentURL != nil }
  /// A folder on a server: polled, downloaded on demand, no Trash.
  var isRemote: Bool { RemoteURL.isRemote(currentURL) }
  /// Recents, Shared or a tag's files (sidebar), not a folder.
  var isPlaceView: Bool { PlaceURL.isPlaceURL(currentURL) }
  /// A listing that is not a folder walk: search narrows it instead of walking.
  var listsVirtually: Bool { isRemote || isPlaceView }
  /// The server's top folder: its provider knows where the user's part starts.
  var isRemoteRoot: Bool {
    isRemote && (providers.resolve(currentURL)?.isRoot(currentURL) ?? RemoteURL.isRoot(currentURL))
  }
  /// Where Up goes; nil at a volume's, an archive's or a server's top.
  var parentURL: URL? {
    if isRemote { return isRemoteRoot ? nil : RemoteURL.parent(of: currentURL) }
    return StandardLocations.parent(of: currentURL)
  }
  var title: String {
    if isInsideArchive { return ArchiveURL.name(of: currentURL) }
    if isRemoteRoot { return RemoteURL.host(of: currentURL) }
    if let place = PlaceURL.place(of: currentURL) { return place.title }
    let name = currentURL.lastPathComponent
    return name.isEmpty ? currentURL.path : name
  }
  /// Search text is entered: the listing shows results, not the folder
  /// (`isSearchRunning` says whether the walk is still going).
  var showsSearchResults: Bool {
    !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}
