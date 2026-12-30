import SwiftUI

/// How search results are sectioned.
enum ResultGrouping: String, CaseIterable {
  case none, folder, match
  var title: String {
    switch self {
    case .none: return String(localized: "No Grouping")
    case .folder: return String(localized: "By Folder")
    case .match: return String(localized: "By Match")
    }
  }
}

/// Results grouped by parent folder (header = parent path) or by where the
/// text matched (name / contents / both).
struct GroupedResultsView: View {
  @Bindable var pane: PaneModel
  /// Grouping sorts up to 2 000 rows: done when the results change, never in `body`.
  @State private var groups: [Group] = []
  @State private var rowDrag = GroupedRowDrag()
  @FocusState private var focused: Bool

  private struct Group: Identifiable {
    let id: String
    let title: String
    let items: [FileItem]
  }

  private func regroup() {
    switch pane.resultGrouping {
    case .match:
      let dict = Dictionary(grouping: pane.items) { pane.matchSource(for: $0) ?? .name }
      let order: [SearchMatchSource] = [.both, .name, .contents]
      groups = order.compactMap { source in
        guard let items = dict[source], !items.isEmpty else { return nil }
        return Group(id: source.rawValue, title: source.title, items: items)
      }
    case .folder, .none:
      let dict = Dictionary(grouping: pane.items) {
        $0.url.deletingLastPathComponent().standardizedFileURL
      }
      groups = dict.keys.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        .map { Group(id: $0.path, title: displayPath($0), items: dict[$0] ?? []) }
    }
  }

  var body: some View {
    List(selection: $pane.selection) {
      ForEach(groups) { group in
        Section {
          ForEach(group.items) { item in
            HStack(spacing: 6) {
              Image(nsImage: IconProvider.icon(for: item))
                .resizable().frame(width: 16, height: 16)
              Text(NameDirection.plain(item.name)).lineLimit(1).truncationMode(.middle)
              if let source = pane.matchSource(for: item), source != .name {
                Image(systemName: "doc.text.magnifyingglass")
                  .font(.caption)
                  .foregroundStyle(source == .both ? Color.accentColor : .secondary)
                  .help(source.title)
              }
              Spacer()
              Text(Formatters.size(of: item)).foregroundStyle(.secondary).monospacedDigit()
            }
            .tag(item.id)
            // The row's own drag, not a gesture: recognizers inside List rows swallow clicks.
            .itemProvider { [pane, rowDrag] in
              DragDrop.provider(for: item.url, in: pane, allowing: rowDrag.operations)
            }
          }
        } header: {
          Text(group.title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.head)
            .background(GroupedRowDragSetup(drag: rowDrag))
        }
      }
    }
    .contextMenu(forSelectionType: FileItem.ID.self) { ids in
      if ids.isEmpty {
        BackgroundContextMenu(model: pane)
      } else {
        SelectionContextMenu(model: pane, ids: ids)
      }
    } primaryAction: { ids in
      pane.primaryAction(ids)
    }
    .modifier(TakesKeyboard(model: pane, focused: $focused))
    .onChange(of: pane.itemsVersion, initial: true) { _, _ in regroup() }
    .onChange(of: pane.resultGrouping) { _, _ in regroup() }
  }

  /// "/Users/me/x" → "~/x"; "/Users/meow" stays as is.
  private func displayPath(_ url: URL) -> String {
    let home = StandardLocations.home.path
    let path = url.path
    guard FSIdentity.path(path, isInside: home) else { return path }
    return "~" + path.dropFirst(home.count)
  }
}
