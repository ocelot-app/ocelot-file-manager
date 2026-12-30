import SwiftUI

/// Trailing inspector (⌥⌘I): one item → details + tag editor; several → summary;
/// none → the current folder.
struct InfoPanelView: View {
  @Bindable var pane: PaneModel
  var close: () -> Void = {}

  /// How far the user can drag the panel. Every row must fit the narrowest,
  /// in every language, or the content spills over the file area beside it.
  static let widthRange = 240.0...480.0

  var body: some View {
    VStack(spacing: 0) {
      InfoPanelHeader(close: close)
      Divider()
      details
    }
  }

  private var details: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        let selected = pane.selectedItems
        if let row = pane.window?.inspectedRow {
          let current = pane.window?.sidebar?.current(row) ?? row
          SingleItemInfo(pane: pane, item: current.item, tagsAreKnown: current.facts?.tags != nil)
            .id(row.item.id)  // nothing typed or read for one row may reach the next
        } else if selected.count == 1, let item = selected.first {
          SingleItemInfo(pane: pane, item: item)
        } else if selected.count > 1 {
          MultiItemInfo(pane: pane, items: selected)
        } else {
          FolderInfo(pane: pane)
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// "Properties" title bar: as tall as the path bar next to it (PaneChrome.barHeight).
struct InfoPanelHeader: View {
  var close: () -> Void

  var body: some View {
    HStack {
      Text("Properties").font(.headline)
      Spacer()
      Button(action: close) {
        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
      }
      // same hover feedback as the breadcrumb and tab-strip icons
      .buttonStyle(HoverIconButtonStyle())
      .help("Close (⌥⌘I)")
      .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, 14)
    .frame(height: PaneChrome.barHeight)
  }
}

private struct SingleItemInfo: View {
  @Bindable var pane: PaneModel
  let item: FileItem
  /// False while a sidebar row's tags are being read: shown as none, a tag
  /// the item has could be set again instead of cleared.
  var tagsAreKnown = true
  @Environment(CommandRegistry.self) private var registry
  @State private var copied = false
  /// Permissions of the item: the Mode line here, the sections below.
  @State private var permissions = PermissionsEditor()
  /// Whether the item carries its own icon (Remove Custom Icon is offered).
  @State private var hasCustomIcon = false

  var body: some View {
    header

    Divider()

    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
      GridRow {
        Text("Size").foregroundStyle(.secondary)
        sizeView
      }
      GridRow {
        Text("Created").foregroundStyle(.secondary)
        Text(item.created.map { Formatters.dateTime.string(from: $0) } ?? "—")
      }
      GridRow {
        Text("Modified").foregroundStyle(.secondary)
        Text(Formatters.modified(of: item))
      }
      whereRow
      if let link = item.link { linkRows(link) }
      if item.isArchive {
        GridRow {
          Text("Format").foregroundStyle(.secondary)
          Text(ArchiveFormat.displayName(forName: item.name))
        }
      }
      if !permissions.permissions.isEmpty {
        GridRow {
          Text("Mode").foregroundStyle(.secondary)
          ModeValue(editor: permissions)
        }
      }
    }
    .font(.callout)
    // every value can be selected and copied; Where and Original stay buttons
    .textSelection(.enabled)
    .task(id: "\(item.id)|\(item.modified?.timeIntervalSinceReferenceDate ?? 0)") {
      pane.measureForProperties(item)
    }
    .onDisappear { pane.stopMeasuringForProperties() }

    if pane.canChooseApp(for: item) {
      Divider()
      OpenWithSection(pane: pane, item: item)
    }

    if item.url.isFileURL, tagsAreKnown {  // archive entries carry no tags
      Divider()
      TagChipsSection(pane: pane, item: item)
    }

    if item.url.isFileURL, !item.isSymlink {
      PermissionsSections(pane: pane, targets: [item.url], editor: permissions)
    }
  }

  /// Thumbnail, icon buttons, the name (with a warning for a reversing character), the kind.
  private var header: some View {
    VStack(alignment: .center, spacing: 8) {
      ItemThumbnail(item: item, side: 112, iconRevision: pane.iconRevision)
      iconButtons
      Text(NameDirection.plain(item.name)).font(.headline).multilineTextAlignment(.center)
        .textSelection(.enabled)
      if NameDirection.hasOverride(item.name) {
        Label(
          "The name contains an invisible character that reverses the letters after it.",
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
      }
      Text(InfoPanelText.kind(of: item)).font(.subheadline).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
  }

  /// Click copies the full path; the label says so for a moment.
  private var whereRow: some View {
    GridRow {
      Text("Where").foregroundStyle(.secondary)
      Button {
        PasteboardService.shared.copyString(LocationText.address(of: item.url) ?? item.url.path)
        copied = true
        Task {
          try? await Task.sleep(for: Timing.copiedFeedback)
          copied = false
        }
      } label: {
        Text(copied ? String(localized: "Copied") : item.url.deletingLastPathComponent().path)
          .lineLimit(3).truncationMode(.middle).multilineTextAlignment(.leading)
      }
      .buttonStyle(.plain)
      .foregroundStyle(copied ? .green : .primary)
      .help("Click to copy the full path")
    }
  }

  /// Link type, the original (click shows it) and Edit Link Target.
  @ViewBuilder private func linkRows(_ link: LinkInfo) -> some View {
    GridRow {
      Text("Type").foregroundStyle(.secondary)
      Text(InfoPanelText.linkType(link))
    }
    GridRow {
      Text("Original").foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 4) {
        Button {
          pane.showOriginal(of: item)
        } label: {
          Text(link.targetURL?.path ?? link.rawTarget)
            .lineLimit(3).truncationMode(.middle).multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .disabled(link.isBroken || !CommandRegistry.ready(pane))
        .help("Show Original")
        if let status = Self.linkStatus(link) {
          Text(status).font(.caption).foregroundStyle(.orange)
        }
        Button(registry.title(for: .editLinkTarget)) {
          pane.beginEditingLinkTarget(item)
        }
        .controlSize(.small)
        .disabled(!item.url.isFileURL || !CommandRegistry.ready(pane))
      }
    }
  }

  static func linkStatus(_ link: LinkInfo) -> String? {
    switch link.target {
    case .missing: return String(localized: "Broken: the original no longer exists.")
    case .notConnected: return String(localized: "The disk it is on is not connected.")
    case .cycle: return String(localized: "Broken: the link points to itself.")
    case .unreachable: return String(localized: "A folder on the way is not accessible.")
    case .remote: return String(localized: "On a network volume; checked when opened.")
    case .folder, .package, .file:
      if link.kind == .symlink, !link.rawTarget.hasPrefix("/") {
        return String(localized: "Relative link: “\(NameDirection.isolated(link.rawTarget))”")
      }
      return nil
    }
  }

  /// Change Icon… / Remove Custom Icon (folders), rendered from the registry.
  @ViewBuilder private var iconButtons: some View {
    if pane.canChangeIcon(of: item) {
      // Side by side while they fit the panel, else one above the other.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) { iconButtonList }
        VStack(spacing: 6) { iconButtonList }
      }
      .controlSize(.small)
      .task(id: "\(item.id)#\(pane.iconRevision)") {
        hasCustomIcon = await PaneModel.hasCustomIcon(item)
      }
    }
  }

  @ViewBuilder private var iconButtonList: some View {
    // The item named in the panel, which need not be the pane's selection.
    iconButton(.changeIcon) { pane.chooseIcon(for: item) }
    if hasCustomIcon { iconButton(.removeCustomIcon) { pane.removeCustomIcon(of: item) } }
  }

  private func iconButton(_ id: CommandID, action: @escaping () -> Void) -> some View {
    Button(registry.title(for: id), action: action)
      .disabled(!registry.isEnabled(id, pane: pane, selection: [item]))
  }

  /// Folders are measured as soon as Properties show them, with a live total; the same numbers feed the Size column.
  @ViewBuilder
  private var sizeView: some View {
    switch pane.folderSizeState(for: item) {
    case .unavailable where item.isNavigable && ArchiveURL.isArchiveURL(item.url):
      Text("—").help("Sizes of folders inside archives are not computed.")
    case .unavailable where item.isNavigable && RemoteURL.isRemote(item.url):
      Text("—").help("Folder sizes are not calculated on servers.")
    case .unavailable where item.isNavigable:
      Text("—").help("Folder sizes are not calculated on network volumes.")
    case .unavailable:
      Text(Formatters.size(of: item))
    case .known, .computing, .unknown:
      let entry = pane.folderSizes?.cachedEntry(for: item)
      let counting = pane.folderSizes?.isComputing(item.id) ?? false
      Text(
        InfoPanelText.folderSize(
          known: entry, counting: counting, live: pane.liveFolderSize(for: item))
      )
      .help(entry?.hasUnreadable == true ? "Some folders inside could not be read." : "")
      .foregroundStyle(counting ? .secondary : .primary)
    }
  }
}
