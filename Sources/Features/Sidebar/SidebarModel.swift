import Foundation
import Observation

/// Sidebar data: shared favorites, two lazy tree roots, mounted volumes and cloud folders.
@MainActor
@Observable
final class SidebarModel {
  let favoritesStore: FavoritesStore
  struct VolumeEntry: Identifiable {
    let volume: StandardLocations.Volume
    let node: TreeNode
    var id: String { volume.id }
  }
  struct CloudEntry: Identifiable {
    let location: StandardLocations.CloudLocation
    let node: TreeNode
    var id: String { location.id }
  }

  let homeRoot: TreeNode
  /// Every mounted volume as an expandable root (boot disk first), with capacity.
  /// Set here and by `SidebarModel+Capacity`, which changes only the numbers.
  var volumeEntries: [VolumeEntry] = []

  /// Volumes being ejected: their button shows progress, a second click does nothing.
  private(set) var ejecting: Set<String> = []

  /// False when `volume` is already on its way out.
  func beginEjecting(_ volume: StandardLocations.Volume) -> Bool {
    ejecting.insert(volume.id).inserted
  }

  func endEjecting(_ volume: StandardLocations.Volume) {
    ejecting.remove(volume.id)
  }

  /// Lets go of the volume before it is unmounted: the tree's watchers on it
  /// and its expanded branch. Open watches are not what makes a disk busy,
  /// but a listing of a disk that is going away is of no use.
  func releaseVolume(_ volume: StandardLocations.Volume) {
    watcherPool.release(atOrBelow: volume.url)
    volumeEntries.first { $0.volume.id == volume.id }?.node.setExpanded(false)
  }

  /// The mounted volume whose root is `url`, if it can be ejected (no disk access).
  func ejectableVolume(at url: URL) -> StandardLocations.Volume? {
    guard url.isFileURL else { return nil }
    let path = url.standardizedFileURL.path
    return volumeEntries.first { $0.volume.id == path && $0.volume.canEject }?.volume
  }
  private(set) var cloudEntries: [CloudEntry] = []
  private let loader: TreeLoader
  /// One descriptor per expanded node, LRU-capped at 64: descriptors are a
  /// budget. One pool for every window's tree: the cap is the app's, not
  /// each window's.
  let watcherPool: TreeWatcherPool
  @MainActor static let sharedWatcherPool = TreeWatcherPool(capacity: 64)
  /// Bumped by every location reload: an older enumeration landing late
  /// would bring back a volume that was just ejected.
  private var locationsGeneration = 0
  private var volumeObserver: NSObjectProtocol?
  /// Activation and finished file operations: free space may have moved.
  private var capacityObservers: [NSObjectProtocol] = []
  /// The running capacity read, and whether another was asked for meanwhile
  /// (`SidebarModel+Capacity`).
  @ObservationIgnored var capacityTask: Task<Void, Never>?
  @ObservationIgnored var capacityRequested = false
  /// The least time between two capacity reads; tests shorten it.
  @ObservationIgnored var capacityInterval = SidebarModel.defaultCapacityInterval
  /// Reads one volume's capacity; tests count the reads.
  @ObservationIgnored var readCapacity:
    @Sendable (StandardLocations.Volume) -> StandardLocations.Volume = {
      $0.withCurrentCapacity()
    }
  private var settingsObserver: NSObjectProtocol?
  private var archivesInTree = AppSettings.archivesInTree
  /// Sidebar ▸ Tags: colour tags, then every other tag in use under Home.
  private(set) var tagNames = FinderTags.colourNames
  private var tagTask: Task<Void, Never>?

  init(
    registry: ProviderRegistry, favorites: FavoritesStore,
    watcherPool: TreeWatcherPool? = nil
  ) {
    self.watcherPool = watcherPool ?? Self.sharedWatcherPool
    favoritesStore = favorites
    loader = TreeLoader(registry: registry)
    homeRoot = TreeNode(
      url: StandardLocations.home, name: String(localized: "Home"), loader: loader,
      pool: self.watcherPool)
    reloadLocations()
    volumeObserver = NotificationCenter.default.addObserver(
      forName: AppLifecycle.volumesDidChange, object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.reloadLocations() }
    }
    capacityObservers = [AppLifecycle.didBecomeActive, AppLifecycle.diskSpaceMayHaveChanged].map {
      name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in
        Task { @MainActor [weak self] in self?.refreshCapacities() }
      }
    }
    // The "archives in the tree" setting re-lists what is open; other settings do not touch the tree.
    settingsObserver = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.applyTreeSettingsIfChanged() }
    }
  }

  /// The window is gone: stop browsing the network, drop the tag scan and
  /// the observers, so nothing keeps running for a sidebar nobody sees.
  func retire() {
    nearby.stop()
    tagTask?.cancel()
    tagTask = nil
    if let volumeObserver { NotificationCenter.default.removeObserver(volumeObserver) }
    if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    volumeObserver = nil
    settingsObserver = nil
    for observer in capacityObservers { NotificationCenter.default.removeObserver(observer) }
    capacityObservers = []
    capacityTask?.cancel()
    capacityTask = nil
  }

  private func applyTreeSettingsIfChanged() {
    let now = AppSettings.archivesInTree
    guard now != archivesInTree else { return }
    archivesInTree = now
    refreshExpandedTree()
  }

  /// Re-lists every expanded node under every root.
  func refreshExpandedTree() {
    for root in [homeRoot] + volumeEntries.map(\.node) + cloudEntries.map(\.node) {
      root.refreshExpandedSubtree()
    }
  }

  /// The URL behind a sidebar selection id (tree nodes know theirs; favorites
  /// and volumes are plain paths). Nil when no loaded node carries that id.
  func url(forSelectionID id: String) -> URL? {
    let roots = [homeRoot] + volumeEntries.map(\.node) + cloudEntries.map(\.node)
    for root in roots {
      if let node = root.find(id: id) { return node.url }
    }
    return nil
  }

  /// Re-reads the tags in use (Spotlight) when the Tags section opens; tags
  /// added in Properties lately show at once, before the index has them.
  func refreshTags() {
    tagTask?.cancel()
    let home = StandardLocations.home
    tagTask = Task { [weak self] in
      let found = await TagCatalog.tagNames(in: home)
      guard !Task.isCancelled, let self else { return }
      self.tagNames = FinderTags.sidebarOrder(known: found + AppSettings.recentTags)
    }
  }

  // MARK: Volumes by place in the tree

  /// The startup disk (its own root, "Macintosh HD").
  var bootVolume: VolumeEntry? {
    volumeEntries.first { $0.volume.isStartupDisk }
  }
  /// Local disks other than the startup disk.
  var externalVolumes: [VolumeEntry] {
    volumeEntries.filter {
      !$0.volume.isNetwork && !$0.volume.isStartupDisk
    }
  }
  /// Mounted network shares: listed inside Network, except those mounted
  /// from a nearby computer — its one row stands for them, with one ⏏:
  /// disconnecting the computer disconnects every share.
  var networkVolumes: [VolumeEntry] {
    allNetworkVolumes.filter { Self.computerName(ofShare: $0.volume) == nil }
  }

  private var allNetworkVolumes: [VolumeEntry] { volumeEntries.filter(\.volume.isNetwork) }

  /// The nearby computer a mounted share comes from, by the name it was
  /// mounted under (`smb://Name._smb._tcp.local/share`); nil for a share
  /// mounted by address.
  nonisolated static func computerName(ofShare volume: StandardLocations.Volume) -> String? {
    guard volume.isNetwork, let server = volume.serverURL else { return nil }
    return ScreenSharing.bonjourName(inServerURL: server)
  }

  /// The mounted shares of a nearby computer, which its row's ⏏ disconnects.
  func mountedShares(of server: BonjourBrowser.Server) -> [StandardLocations.Volume] {
    allNetworkVolumes.map(\.volume).filter { Self.computerName(ofShare: $0) == server.name }
  }

  // MARK: Nearby servers (Network)

  @ObservationIgnored private let nearby = BonjourBrowser()

  /// The computers Network shows: those the network announces, plus any a
  /// mounted share came from while the network has lost it for a moment
  /// (after sleep the browser starts over). The rows must not come and go
  /// with the browser: a share's row would flicker in and out, and an
  /// expanded one leaves its children drawn loose below the tree.
  var nearbyServers: [BonjourBrowser.Server] {
    Self.computers(announced: nearby.servers, mountedFrom: allNetworkVolumes.map(\.volume))
  }

  nonisolated static func computers(
    announced: [BonjourBrowser.Server], mountedFrom shares: [StandardLocations.Volume]
  ) -> [BonjourBrowser.Server] {
    var known = Set(announced.map(\.name))
    var rows = announced
    for share in shares {
      guard let name = computerName(ofShare: share), known.insert(name).inserted else { continue }
      rows.append(
        BonjourBrowser.Server(name: name, serviceType: BonjourBrowser.smbType, scheme: "smb"))
    }
    return rows
  }
  var nearbyProblem: String? { nearby.problem }
  /// Whether a computer's row offers Share Screen….
  func offersScreen(_ server: BonjourBrowser.Server) -> Bool {
    server.sharesScreen || (nearby.screensUnknown && server.scheme != "nfs")
  }

  func setBrowsingNearby(_ browsing: Bool) {
    if browsing { nearby.start() } else { nearby.stop() }
  }

  /// Opens a nearby server: an SMB or AFP server shows its shared folders in
  /// the pane; NFS mounts through macOS; a Mac that offers only its screen
  /// opens in Screen Sharing (there is nothing to mount).
  func connect(nearbyID id: String, pane: PaneModel) {
    // The rows: announced computers and the ones only known by a mounted share.
    guard let server = nearbyServers.first(where: { $0.id == id }) else { return }
    if server.isScreenOnly {
      shareScreen(of: server.name, pane: pane)
      return
    }
    guard let url = server.url else { return }
    if let place = PaneModel.serverPlace(for: url) {
      pane.navigate(to: place)
      return
    }
    NetworkMountService.mount(url) { [weak pane] result in
      switch result {
      case .success(let mountpoints):
        NetworkMountService.remember(url)
        MountTable.shared.refresh()
        NotificationCenter.default.post(name: AppLifecycle.volumesDidChange, object: nil)
        if let first = mountpoints.first { pane?.navigate(to: first) }
      case .failure(let failure):
        if failure.isReportable { pane?.alertMessage = failure.localizedDescription }
      }
    }
  }

  /// The place a nearby server's row stands for, when it lists shares.
  func place(forNearby server: BonjourBrowser.Server) -> URL? {
    server.url.flatMap(PaneModel.serverPlace(for:))
  }

  /// The system's Screen Sharing for a Mac found nearby.
  func shareScreen(of name: String, pane: PaneModel) {
    Task { [weak pane] in
      if await !ScreenSharingService.open(bonjourName: name) {
        pane?.alertMessage = ScreenSharingService.failure(host: name)
      }
    }
  }

  /// The nearby Mac behind a mounted share, when it shares its screen.
  func screenSharingName(forShareAt url: URL) -> String? {
    guard
      let volume = allNetworkVolumes.first(where: { $0.volume.url == url.standardizedFileURL })?
        .volume,
      let server = volume.serverURL, let name = ScreenSharing.bonjourName(inServerURL: server)
    else { return nil }
    return nearby.servers.contains { $0.name == name && $0.sharesScreen } ? name : nil
  }

  // Favorites API forwarded for existing call sites.
  var favorites: [FavoriteLocation] { favoritesStore.favorites }
  /// False when the list is full: `pane` then says so, as the pane's own command does.
  @discardableResult
  func addFavorite(_ url: URL, reportingTo pane: PaneModel? = nil) -> Bool {
    let added = favoritesStore.add(url)
    if !added, pane != nil, !favoritesStore.isFavorite(url) {
      pane?.alertMessage = PaneModel.favoritesFullMessage
    }
    return added
  }

  /// The folders among dropped items become favorites; files are ignored. The
  /// check stats the disk, so it runs off the main actor (a dead share would
  /// freeze the window).
  func addFavorites(amongDropped urls: [URL], reportingTo pane: PaneModel) {
    Task { @MainActor [weak self] in
      let folders = await Task.detached(priority: .userInitiated) {
        urls.filter { FSAccess.isReadableDirectory($0) }
      }.value
      for folder in folders { self?.addFavorite(folder, reportingTo: pane) }
    }
  }
  func removeFavorite(_ id: FavoriteLocation.ID) { favoritesStore.remove(id) }
  func restoreDefaultFavorites() { favoritesStore.restoreDefaults() }
  var favoritesLackDefaults: Bool { favoritesStore.lacksDefaults }
  func isFavorite(_ url: URL) -> Bool { favoritesStore.isFavorite(url) }

  /// Rebuilds volume/cloud roots; nodes for paths that still exist are kept
  /// (their expansion and loaded children survive), capacity numbers refresh.
  func reloadLocations() {
    locationsGeneration &+= 1
    let generation = locationsGeneration
    Task { [weak self] in
      // Volume enumeration touches every mount point: never on the main actor
      // (a dead share would freeze the sidebar). MountTable is refreshed here,
      // the single place that reacts to mount/unmount events.
      let (volumes, clouds) = await Task.detached(priority: .userInitiated) {
        () -> ([StandardLocations.Volume], [StandardLocations.CloudLocation]) in
        MountTable.shared.refresh()
        return (StandardLocations.mountedVolumes(), StandardLocations.cloudLocations())
      }.value
      guard let self, generation == self.locationsGeneration else { return }
      self.apply(volumes: volumes, clouds: clouds)
    }
  }

  private func apply(volumes: [StandardLocations.Volume], clouds: [StandardLocations.CloudLocation])
  {
    let previousVolumes = Dictionary(uniqueKeysWithValues: volumeEntries.map { ($0.id, $0.node) })
    volumeEntries = volumes.map { volume in
      VolumeEntry(
        volume: volume,
        node: previousVolumes[volume.id]
          ?? TreeNode(url: volume.url, name: volume.name, loader: loader, pool: watcherPool))
    }
    let previousCloud = Dictionary(uniqueKeysWithValues: cloudEntries.map { ($0.id, $0.node) })
    cloudEntries = clouds.map { location in
      CloudEntry(
        location: location,
        node: previousCloud[location.id]
          ?? TreeNode(url: location.url, name: location.name, loader: loader, pool: watcherPool))
    }
  }

  /// What was last read of the rows pointed at, by item id (SidebarModel+Rows).
  var rowFacts: [FileItem.ID: RowFacts] = [:]
  /// The newest read of each row: an older one that lands late is dropped.
  @ObservationIgnored var newestFactsRead: [FileItem.ID: Int] = [:]
  @ObservationIgnored var factsGeneration = 0

  /// The row whose name is being typed; its row draws the field.
  private(set) var renaming: TreeSubject?

  /// One name is edited at a time: a rename open in the pane ends first.
  func beginRename(_ subject: TreeSubject, pane: PaneModel) {
    guard subject.mayGo, !pane.refusesEssential([subject.item]) else { return }
    pane.abandonRename()
    renaming = subject
  }

  func endRename() { renaming = nil }

  /// An item was renamed in Ocelot: its branch opens again under the new name.
  func itemRenamed(from old: URL, to new: URL) {
    rowFacts[old.path] = nil
    for root in [homeRoot] + cloudEntries.map(\.node) + volumeEntries.map(\.node) {
      root.keepBranchOpen(from: old.standardizedFileURL.path, to: new.standardizedFileURL.path)
    }
  }

  /// Entries of `folders` were changed by a command: the tree shows them
  /// without waiting for a watcher, which a network volume does not have.
  func relist(_ folders: Set<URL>) {
    let paths = Set(folders.map(\.standardizedFileURL.path))
    let roots = [homeRoot] + cloudEntries.map(\.node) + volumeEntries.map(\.node)
    for root in roots { root.relist(paths) }
  }

  /// Expand the tree to `url`: Home root inside Home, otherwise the deepest
  /// matching volume/cloud root.
  func reveal(_ url: URL) async {
    guard url.isFileURL else { return }  // archives and servers are not in the tree
    if CloudDrive.segments(of: url) != nil,
      let drive = cloudEntries.first(where: {
        $0.node.url.path == CloudDrive.drive.standardizedFileURL.path
      })
    {
      _ = await drive.node.reveal(url)  // an app's folder lives under iCloud Drive in the tree
      return
    }
    let roots = [homeRoot] + cloudEntries.map(\.node) + volumeEntries.map(\.node)
    if let best = Self.deepestRoot(containing: url, among: roots.map(\.url)),
      let node = roots.first(where: { $0.url == best })
    {
      _ = await node.reveal(url)
    }
  }

  /// One tree per path: the deepest root holding `url` shows it —
  /// a folder in Home in the Home tree, never the startup disk's; a cloud
  /// provider's folder (inside Home's Library) in its own tree; the disk only for what lies
  /// outside every other root.
  nonisolated static func deepestRoot(containing url: URL, among roots: [URL]) -> URL? {
    let path = url.standardizedFileURL.path
    return
      roots
      .filter { FSIdentity.path(path, isInside: $0.standardizedFileURL.path) }
      .max { $0.standardizedFileURL.path.count < $1.standardizedFileURL.path.count }
  }
}
