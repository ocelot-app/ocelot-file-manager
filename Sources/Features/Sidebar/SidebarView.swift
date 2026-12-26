import SwiftUI

/// The sidebar: ONE tree — the groups
/// Favorites, Network and Tags are rows with grey labels, the system places
/// are roots in the user's order (Settings ▸ Sidebar), icons in the user's style.
struct SidebarView: View {
  @Bindable var pane: PaneModel
  let model: SidebarModel
  @State private var selection: String?
  /// Insurance against a hypothetical race (see SidebarMirror).
  @State private var mirror = SidebarMirror()
  @State private var revealTask: Task<Void, Never>?
  @Environment(CommandRegistry.self) private var registry
  @Environment(RemoteServers.self) private var servers
  @Environment(\.openSettings) private var openSettings
  @AppStorage(AppSettings.Key.listSize) private var listSizeRaw = AppSettings.ListSize.medium
    .rawValue
  private var size: AppSettings.ListSize { AppSettings.ListSize(rawValue: listSizeRaw) ?? .medium }
  @AppStorage(AppSettings.Key.collapsedSidebarSections) private var collapsedRaw = SidebarSections
    .defaultCollapsed
  @AppStorage(AppSettings.Key.sidebarOrder) private var orderRaw = ""
  @AppStorage(AppSettings.Key.sidebarHidden) private var hiddenRaw = SidebarLayout.hiddenSetting(
    SidebarItem.hiddenByDefault)
  @AppStorage(AppSettings.Key.sidebarTextTags) private var showsTextTags = true
  @AppStorage(AppSettings.Key.sidebarIconStyle) private var iconStyleRaw = SidebarPalette.Style
    .colored.rawValue

  static let connectSelectionID = "ocelot://connect"
  static let nearbySelectionPrefix = "ocelot-nearby://"
  /// A selection id names one row, and the folder of a favorite or of
  /// Applications is also a node of the tree: those rows carry their path
  /// behind this prefix, the tree's nodes the plain path.
  static let bookmarkSelectionPrefix = "ocelot-bookmark://"

  var body: some View {
    List(selection: $selection) {
      ForEach(SidebarLayout.visible(order: orderRaw, hidden: hiddenRaw)) { item in root(item) }
    }
    .sheet(
      isPresented: Binding(
        get: { pane.window?.connectSheetPresented ?? false },
        set: { pane.window?.connectSheetPresented = $0 })
    ) {
      ConnectToServerView(pane: pane)
    }
    .listStyle(.sidebar)
    .environment(\.sidebarListSize, size)
    .environment(\.sidebarIconStyle, SidebarPalette.style(from: iconStyleRaw))
    .onChange(of: expanded(.tags).wrappedValue, initial: true) { _, open in
      if open { model.refreshTags() }  // the tags in use are asked of Spotlight when shown
    }
    .onChange(of: expanded(.network).wrappedValue, initial: true) { _, open in
      model.setBrowsingNearby(open)  // Bonjour runs only while Network is open
    }
    .onChange(of: selection) { _, id in
      guard mirror.shouldChoose(id, activePane: ObjectIdentifier(pane)), let id else { return }
      choose(id)
    }
    .onChange(of: pane.currentURL, initial: true) { _, url in
      // A row the user chose that already shows this folder stays selected:
      // Downloads clicked in the Home tree must not jump to the Favorites row.
      if !Self.rowShows(url, selection: selection, servers: servers) {
        mirrorSelection(
          Self.selectionID(for: url, servers: servers, bookmarked: isBookmarked(url)))
      }
      // One reveal at a time: rapid navigation must not expand several branches at once.
      revealTask?.cancel()
      revealTask = Task { await model.reveal(url) }
    }
  }

  @ViewBuilder
  private func root(_ item: SidebarItem) -> some View {
    switch item {
    case .favorites:
      SidebarFavoritesGroup(
        pane: pane, sidebar: model, isExpanded: expanded(.favorites),
        importFromFinder: { registry.perform(.importFinderFavorites, pane: pane) },
        customize: openSidebarSettings)
    case .home:
      TreeRowView(
        node: model.homeRoot, pane: pane, sidebar: model, symbol: SidebarItem.home.symbol,
        tint: .home)
    case .disk:
      if let boot = model.bootVolume { VolumeTreeRowView(entry: boot, pane: pane, sidebar: model) }
    case .applications:
      SidebarPlaceRow(
        item: item, selectionID: Self.bookmarkSelectionPrefix + StandardLocations.applications.path,
        pane: pane, sidebar: model, url: StandardLocations.applications, role: .system)
    case .cloud:
      ForEach(model.cloudEntries) { entry in
        TreeRowView(
          node: entry.node, pane: pane, sidebar: model,
          symbol: entry.location.url.path == CloudDrive.drive.path ? "icloud" : "cloud",
          tint: .cloud)
      }
    case .externalDisks:
      ForEach(model.externalVolumes) { entry in
        VolumeTreeRowView(entry: entry, pane: pane, sidebar: model)
      }
    case .recents:
      listRow(item, .recents)
    case .shared:
      listRow(item, .shared)
    case .airDrop:
      listRow(item, .airDrop)
    case .network:
      SidebarNetworkGroup(
        pane: pane, sidebar: model, servers: servers, isExpanded: expanded(.network))
    case .tags:
      SidebarTagsGroup(sidebar: model, showsTextTags: showsTextTags, isExpanded: expanded(.tags))
    case .bin:
      SidebarPlaceRow(
        item: item, selectionID: StandardLocations.trash.path, pane: pane, sidebar: model,
        url: StandardLocations.trash, role: .trash)
    }
  }

  /// Recents, Shared, AirDrop: rows that open a list, not a folder.
  @ViewBuilder
  private func listRow(_ item: SidebarItem, _ place: Place) -> some View {
    if let url = PlaceURL.url(for: place) {
      SidebarPlaceRow(
        item: item, selectionID: url.absoluteString, pane: pane, sidebar: model, url: url,
        role: .list)
    }
  }

  /// What choosing a row means.
  enum Choice: Equatable {
    case connect
    case nearby(String)
    case server(URL)
    case place(URL)
    /// A group row (Favorites, Network, Tags): it folds or opens.
    case group(SidebarSections.Name)
    /// A folder by its absolute path (tree nodes, bookmarks, Bin, Applications).
    case folder(String)
    /// Nothing to do: the row carries no place.
    case none
  }

  /// A group row has no tag of its own: SwiftUI hands over the root's
  /// identifier ("favorites"), which must never be read as a path.
  static func choice(for id: String, servers: RemoteServers) -> Choice {
    if id == connectSelectionID { return .connect }
    if id.hasPrefix(nearbySelectionPrefix) {
      return .nearby(String(id.dropFirst(nearbySelectionPrefix.count)))
    }
    if id.hasPrefix(bookmarkSelectionPrefix) {
      return .folder(String(id.dropFirst(bookmarkSelectionPrefix.count)))
    }
    if let group = SidebarSections.Name(rawValue: id) { return .group(group) }
    if let server = servers.url(forSelectionID: id) { return .server(server) }
    if let place = URL(string: id), PlaceURL.isPlaceURL(place) { return .place(place) }
    return id.hasPrefix("/") ? .folder(id) : .none
  }

  /// A row was chosen: a place, a server, a nearby device to connect, Connect
  /// to Server, a group, or a folder (a tree node's own URL — a path inside an
  /// archive is not a folder on disk).
  private func choose(_ id: String) {
    let mirrored = Self.selectionID(
      for: pane.currentURL, servers: servers, bookmarked: isBookmarked(pane.currentURL))
    switch Self.choice(for: id, servers: servers) {
    case .connect:
      mirrorSelection(mirrored)
      pane.window?.connectSheetPresented = true
    case .nearby(let server):
      mirrorSelection(mirrored)
      model.connect(nearbyID: server, pane: pane)
    case .group(let group):
      mirrorSelection(mirrored)
      expanded(group).wrappedValue.toggle()
    case .server(let url), .place(let url):
      if url != pane.currentURL { pane.navigate(to: url) }
    case .folder(let path):
      // The selection also mirrors the pane (below): only a real change navigates.
      guard path != pane.currentURL.path else { return }
      pane.navigate(
        to: model.url(forSelectionID: path) ?? URL(fileURLWithPath: path, isDirectory: true))
    case .none:
      mirrorSelection(mirrored)
    }
  }

  /// Shows the pane's folder as the selection; noted, so the change it causes
  /// is known as the sidebar's own (SidebarMirror). Only a real change is
  /// noted: an unchanged selection reports nothing that would clear the note.
  private func mirrorSelection(_ id: String) {
    guard selection != id else { return }
    mirror.willMirror(id, for: ObjectIdentifier(pane))
    selection = id
  }

  /// Settings ▸ Sidebar.
  private func openSidebarSettings() {
    UserDefaults.standard.set(
      SettingsView.SettingsTab.sidebar.rawValue, forKey: AppSettings.Key.settingsTab)
    openSettings()
  }
}

extension SidebarView {
  /// A row other than the tree's stands for this folder: a favorite, or the shown Applications.
  private func isBookmarked(_ url: URL) -> Bool {
    if model.isFavorite(url) { return true }
    let applications = url.standardizedFileURL.path == StandardLocations.applications.path
    return applications
      && SidebarLayout.visible(order: orderRaw, hidden: hiddenRaw).contains(.applications)
  }

  /// Whether a group is open; the folded ones are remembered across launches.
  private func expanded(_ group: SidebarSections.Name) -> Binding<Bool> {
    Binding(
      get: { !SidebarSections.collapsed(in: collapsedRaw).contains(group) },
      set: { open in collapsedRaw = SidebarSections.setting(group, open: open, in: collapsedRaw) })
  }

  /// Whether the selected row is a folder row for `url`: the tree's node and a
  /// favorite are two rows for one folder, and either one shows it.
  static func rowShows(_ url: URL, selection: String?, servers: RemoteServers) -> Bool {
    guard let selection, url.isFileURL,
      case .folder(let path) = choice(for: selection, servers: servers)
    else { return false }
    return path == url.path
  }

  /// The row that mirrors the pane's folder: its own row when a favorite or
  /// Applications stands for it (`bookmarked`), else a tree node's path, a
  /// saved server's row, or nothing (a server reached by address matches no
  /// row — and its path must not light up a local node of the same name).
  static func selectionID(for url: URL, servers: RemoteServers, bookmarked: Bool = false)
    -> String
  {
    if bookmarked, url.isFileURL { return bookmarkSelectionPrefix + url.standardizedFileURL.path }
    if PlaceURL.isPlaceURL(url) { return url.absoluteString }
    guard RemoteURL.isRemote(url) else { return url.path }
    return servers.selectionID(for: url) ?? "ocelot://remote"
  }
}
