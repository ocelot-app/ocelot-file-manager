import SwiftUI

/// Drop onto a sidebar row = transfer into that folder (highlighted while targeted).
struct SidebarDropTarget: ViewModifier {
  let pane: PaneModel
  let destination: URL
  @State private var targeted = false

  func body(content: Content) -> some View {
    content
      .listRowBackground(targeted ? Color.accentColor.opacity(0.25) : nil)
      .dropDestination(for: DroppedItems.self) { items, _ in
        destination.isFileURL && pane.handleDrop(DroppedItems.merge(items), into: destination)
      } isTargeted: {
        targeted = $0 && destination.isFileURL
      }  // archives are read-only
  }
}

/// Context menu for a folder in the sidebar (tree node or favorite).
struct SidebarFolderMenu: View {
  let pane: PaneModel
  let sidebar: SidebarModel
  let url: URL

  var body: some View {
    Button("Open") { pane.navigate(to: url) }
    Button("Open in New Tab") { pane.window?.newTab(startingAt: url) }
    if url.isFileURL {
      Divider()
      if sidebar.isFavorite(url) {
        Button("Remove from Favorites") { sidebar.removeFavorite(url.standardizedFileURL.path) }
      } else {
        Button("Add to Favorites") { sidebar.addFavorite(url, reportingTo: pane) }
      }
    }
    Button("Copy Path") { PasteboardService.shared.copyString(url.path) }
    if let screen = sidebar.screenSharingName(forShareAt: url) {
      Divider()
      Button("Share Screen…") { sidebar.shareScreen(of: screen, pane: pane) }
    }
    if let volume = sidebar.ejectableVolume(at: url) {
      Divider()
      Button(PaneModel.ejectTitle(for: volume)) { pane.eject(volume) }  // only on a mounted volume
    }
  }
}

/// A mounted volume as a tree root: capacity bar under the name, eject
/// button on every volume but the startup disk.
struct VolumeTreeRowView: View {
  let entry: SidebarModel.VolumeEntry
  let pane: PaneModel
  let sidebar: SidebarModel

  var body: some View {
    TreeRowView(
      node: entry.node, pane: pane, sidebar: sidebar, symbol: symbol,
      tint: entry.volume.isNetwork ? .network : .disk, detail: AnyView(detail),
      accessory: AnyView(accessory))
  }

  private var symbol: String {
    if entry.volume.isNetwork { return "server.rack" }
    return entry.volume.isStartupDisk ? "internaldrive" : "externaldrive"
  }

  @ViewBuilder
  private var detail: some View {
    if let used = entry.volume.usedFraction {
      CapacityBar(used: used)
        .frame(maxWidth: 170)
        .frame(height: 3)
        .padding(.top, 1)
        .help(capacityText)
    }
  }

  @ViewBuilder
  private var accessory: some View {
    if entry.volume.canEject {
      let busy = sidebar.ejecting.contains(entry.volume.id)
      Button {
        pane.eject(entry.volume)
      } label: {
        // The disk may flush for seconds: a spinner shows the click was taken.
        if busy {
          ProgressView().controlSize(.small).frame(width: 16, height: 16)
        } else {
          Image(systemName: "eject").frame(width: 16, height: 16)
        }
      }
      .buttonStyle(HoverIconButtonStyle())
      .disabled(busy)
      .help(PaneModel.ejectTitle(for: entry.volume))
    }
  }

  private var capacityText: String {
    guard let total = entry.volume.totalCapacity, let free = entry.volume.availableCapacity else {
      return ""
    }
    return String(
      localized:
        "\(Formatters.fileSize.string(fromByteCount: total - free)) used of \(Formatters.fileSize.string(fromByteCount: total)) · \(Formatters.fileSize.string(fromByteCount: free)) available"
    )
  }
}

private struct SidebarListSizeKey: EnvironmentKey {
  static let defaultValue = AppSettings.ListSize.medium
}
extension EnvironmentValues {
  var sidebarListSize: AppSettings.ListSize {
    get { self[SidebarListSizeKey.self] }
    set { self[SidebarListSizeKey.self] = newValue }
  }
}

/// Recursive row: DisclosureGroup bound to the node's lazy expansion state.
struct TreeRowView: View {
  let node: TreeNode
  let pane: PaneModel
  let sidebar: SidebarModel
  var symbol: String? = nil
  var tint: SidebarTint = .home
  var detail: AnyView? = nil
  var accessory: AnyView? = nil
  @Environment(\.sidebarListSize) private var size

  var body: some View {
    if node.isLeaf {
      label
    } else {
      DisclosureGroup(isExpanded: Binding(get: { node.isExpanded }, set: node.setExpanded)) {
        if let children = node.children {
          ForEach(children) { child in
            TreeRowView(node: child, pane: pane, sidebar: sidebar)
          }
        } else if node.isLoading {
          ProgressView().controlSize(.small)
        }
      } label: {
        label
      }
    }
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Label {
          Text(NameDirection.plain(node.name)).lineLimit(1).truncationMode(.middle)
        } icon: {
          if let symbol {
            SidebarSymbol(name: symbol, tint: tint)
          } else {
            Image(nsImage: IconProvider.icon(for: node.url, isFolder: true))
              .resizable()
              .frame(width: size.sidebarIconSize, height: size.sidebarIconSize)
          }
        }
        .font(.system(size: size.fontSize))
        .padding(.vertical, size.sidebarRowPadding)
        if node.hadError {
          Image(systemName: "lock.fill")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .help("No access")
        }
        if let accessory {
          Spacer(minLength: 4)
          accessory
        }
      }
      // lets the eject button sit at the trailing edge
      .frame(maxWidth: .infinity, alignment: .leading)
      if let detail { detail }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .tag(node.id)
    .contextMenu {
      SidebarFolderMenu(pane: pane, sidebar: sidebar, url: node.url)
    }
    .modifier(SidebarDropTarget(pane: pane, destination: node.url))
  }
}

/// A root's or group's symbol, coloured by what it stands for in the
/// user's icon style (Settings ▸ Sidebar).
struct SidebarSymbol: View {
  let name: String
  let tint: SidebarTint
  @Environment(\.sidebarListSize) private var size
  @Environment(\.sidebarIconStyle) private var style

  var body: some View {
    Image(systemName: name)
      // one colour reads flat without its second tone
      .symbolRenderingMode(style == .accent ? .hierarchical : .monochrome)
      .foregroundStyle(SidebarPalette.color(for: tint, style: style))
      .font(.system(size: size.sidebarIconSize - 2))
      .frame(width: size.sidebarIconSize, height: size.sidebarIconSize)
  }
}
