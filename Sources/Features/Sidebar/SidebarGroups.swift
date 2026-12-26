import SwiftUI

/// A group row's label (Favorites, Network, Tags). Only Favorites is grey
/// and semibold, which sets the user's own links apart; Network and Tags
/// read like the other places. `menu` adds a "⋯" button that
/// shows while the pointer is over the row.
struct SidebarGroupLabel<Menu: View>: View {
  let item: SidebarItem
  @ViewBuilder var menu: () -> Menu
  @State private var hovering = false
  @Environment(\.sidebarListSize) private var size

  var body: some View {
    HStack(spacing: 4) {
      Label {
        Text(item.title)
          .foregroundStyle(item == .favorites ? .secondary : .primary)
          .fontWeight(item == .favorites ? .semibold : .regular)
      } icon: {
        SidebarSymbol(name: item.symbol, tint: SidebarTint(item))
      }
      .font(.system(size: size.fontSize))
      .padding(.vertical, size.sidebarRowPadding)
      Spacer(minLength: 4)
      if Menu.self != EmptyView.self {
        SidebarMenuButton(menu: menu)
          .opacity(hovering ? 1 : 0)
          .help("Favorites options")
      }
    }
    .onHover { hovering = $0 }
  }
}

/// The "⋯" of a sidebar row. SwiftUI draws it: AppKit's borderless menu
/// style paints the symbol black in a sidebar list, unseen on a dark one.
struct SidebarMenuButton<Items: View>: View {
  @ViewBuilder var menu: () -> Items

  var body: some View {
    Menu {
      menu()
    } label: {
      Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

extension SidebarGroupLabel where Menu == EmptyView {
  init(item: SidebarItem) {
    self.init(item: item) { EmptyView() }
  }
}

/// A place that is not a folder tree: Recents, Shared, AirDrop, Applications, Bin.
struct SidebarPlaceRow: View {
  let item: SidebarItem
  /// The row's id in the sidebar's selection (`SidebarView.selectionID(for:)`).
  let selectionID: String
  let pane: PaneModel
  let sidebar: SidebarModel
  /// The place, and what its menu may do with it.
  let url: URL
  let role: TreeSubject.Role
  @Environment(\.sidebarListSize) private var size

  var body: some View {
    Label {
      Text(item.title)
    } icon: {
      SidebarSymbol(name: item.symbol, tint: SidebarTint(item))
    }
    .font(.system(size: size.fontSize))
    .padding(.vertical, size.sidebarRowPadding)
    .tag(selectionID)
    .modifier(
      SidebarRowCommands(
        pane: pane, sidebar: sidebar,
        subject: sidebar.subject(at: url, name: item.title, role: role)))
  }
}

/// Favorites: the user's bookmarks. Dropping folders on the group
/// row adds them; an empty list says how to fill it.
struct SidebarFavoritesGroup: View {
  let pane: PaneModel
  let sidebar: SidebarModel
  @Binding var isExpanded: Bool
  let importFromFinder: () -> Void
  let customize: () -> Void
  @Environment(\.sidebarListSize) private var size

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      if sidebar.favorites.isEmpty {
        Text("Drag folders here")
          .font(.system(size: size.fontSize - 1))
          .foregroundStyle(.tertiary)
      }
      ForEach(sidebar.favorites) { favorite in row(favorite) }
    } label: {
      SidebarGroupLabel(item: .favorites) { options }
        .contextMenu { options }
        .dropDestination(for: DroppedItems.self) { items, _ in
          let urls = DroppedItems.merge(items).urls.filter(\.isFileURL)
          sidebar.addFavorites(amongDropped: urls, reportingTo: pane)
          return !urls.isEmpty
        }
        // keeps the list from drifting sideways
        .background(SidebarScrollGuard().frame(width: 1, height: 1))
    }
  }

  @ViewBuilder private var options: some View {
    Button("Import Favorites from Finder") { importFromFinder() }
    Button("Restore Default Favorites") { sidebar.restoreDefaultFavorites() }
      .disabled(!sidebar.favoritesLackDefaults)
    Divider()
    Button("Customize Sidebar…") { customize() }
  }

  private func row(_ favorite: FavoriteLocation) -> some View {
    Label {
      Text(NameDirection.plain(favorite.name))
    } icon: {
      SidebarSymbol(name: favorite.symbol, tint: .bookmark)
    }
    .font(.system(size: size.fontSize))
    .padding(.vertical, size.sidebarRowPadding)
    .tag(SidebarView.bookmarkSelectionPrefix + favorite.id)
    // The group's own options stay on the group row: on a bookmark they
    // read as if they acted on that folder.
    .modifier(
      SidebarRowCommands(
        pane: pane, sidebar: sidebar,
        subject: sidebar.subject(at: favorite.url, name: favorite.name, role: .bookmark))
    )
    .modifier(SidebarDropTarget(pane: pane, destination: favorite.url))
  }
}

/// Network, one group with the shares inside: the saved servers
/// and the mounted network volumes on top, the devices the local network
/// announces below in grey, then Connect to Server.
struct SidebarNetworkGroup: View {
  let pane: PaneModel
  let sidebar: SidebarModel
  let servers: RemoteServers
  @Binding var isExpanded: Bool
  @Environment(\.sidebarListSize) private var size

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      RemoteServerRows(servers: servers, pane: pane)
      ForEach(sidebar.networkVolumes) { entry in
        VolumeTreeRowView(entry: entry, pane: pane, sidebar: sidebar)
      }
      ForEach(sidebar.nearbyServers) { server in nearbyRow(server) }
      if let problem = sidebar.nearbyProblem {
        Text(problem).font(.caption).foregroundStyle(.tertiary)
      }
      Label("Connect to Server…", systemImage: "plus.circle")
        .font(.system(size: size.fontSize))
        .foregroundStyle(.secondary)
        .tag(SidebarView.connectSelectionID)
    } label: {
      SidebarGroupLabel(item: .network)
    }
  }

  /// Grey until connected; choosing it asks the system to mount it (or,
  /// for a Mac that offers only its screen, to show that screen). While
  /// some of its shares are mounted it is not grey and has one ⏏ for all.
  private func nearbyRow(_ server: BonjourBrowser.Server) -> some View {
    let mounted = sidebar.mountedShares(of: server)
    return HStack(spacing: 4) {
      Label {
        Text(server.name).foregroundStyle(mounted.isEmpty ? .secondary : .primary)
      } icon: {
        SidebarSymbol(name: server.symbol, tint: mounted.isEmpty ? .nearby : .network)
      }
      Spacer(minLength: 0)
      if !mounted.isEmpty {
        Button {
          for volume in mounted { pane.eject(volume) }
        } label: {
          Image(systemName: "eject")
        }
        .buttonStyle(.borderless)
        .help("Disconnect “\(NameDirection.isolated(server.name))”")
      }
    }
    .font(.system(size: size.fontSize))
    .padding(.vertical, size.sidebarRowPadding)
    // A server that lists its shares is a place: choosing it opens them,
    // and the row lights up while the pane shows them.
    .tag(
      sidebar.place(forNearby: server)?.absoluteString ?? SidebarView.nearbySelectionPrefix
        + server.id
    )
    .help(server.url?.absoluteString ?? server.name)
    .contextMenu {
      if server.url != nil {
        if mounted.isEmpty {
          Button("Connect") { sidebar.connect(nearbyID: server.id, pane: pane) }
        } else {
          Button("Open") { sidebar.connect(nearbyID: server.id, pane: pane) }
        }
      }
      if !mounted.isEmpty {
        Button("Disconnect") {
          for volume in mounted { pane.eject(volume) }
        }
      }
      if sidebar.offersScreen(server) {
        Button("Share Screen…") { sidebar.shareScreen(of: server.name, pane: pane) }
      }
    }
  }
}

/// Tags: colour tags, then (unless switched off) the text tags in use.
struct SidebarTagsGroup: View {
  let sidebar: SidebarModel
  let showsTextTags: Bool
  @Binding var isExpanded: Bool
  @Environment(\.sidebarListSize) private var size

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      ForEach(sidebar.tagNames.filter { showsTextTags || FinderTags.isColour($0) }, id: \.self) {
        tagName in row(tagName)
      }
    } label: {
      SidebarGroupLabel(item: .tags)
    }
  }

  /// A colour tag shows its colour; a text tag an empty circle, so the two
  /// kinds are told apart at a glance.
  @ViewBuilder
  private func row(_ tagName: String) -> some View {
    let isColour = FinderTags.isColour(tagName)
    Label {
      if isColour { Text(LocalizedStringKey(tagName)) } else { Text(verbatim: tagName) }
    } icon: {
      Image(systemName: isColour ? "circle.fill" : "circle")
        .foregroundStyle(isColour ? TagColors.color(for: tagName) : Color.secondary)
        .font(.system(size: size.sidebarIconSize - 6))
        .frame(width: size.sidebarIconSize, height: size.sidebarIconSize)
    }
    .font(.system(size: size.fontSize))
    .padding(.vertical, size.sidebarRowPadding)
    .tag(PlaceURL.url(for: .tag(tagName))?.absoluteString ?? tagName)
  }
}
