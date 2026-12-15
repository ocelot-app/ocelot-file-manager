import SwiftUI

/// List view = the NSTableView-backed table: SwiftUI's Table tolerates no
/// gesture recognizers on its cells, which drag, drop and rename need.
/// Everything else (grid, gallery, search results) stays pure SwiftUI.
struct FileListView: View {
  @Bindable var model: PaneModel
  @Environment(CommandRegistry.self) private var registry
  @AppStorage(AppSettings.Key.listSize) private var listSize = AppSettings.ListSize.medium.rawValue

  var body: some View {
    FileTableView(
      model: model, registry: registry,
      listSize: AppSettings.ListSize(rawValue: listSize) ?? .medium,
      columnIDs: model.visibleColumns.map(\.id)
        + (model.showsSearchResults ? [FileTableView.Coordinator.whereColumnID.rawValue] : []),
      folderViewRevision: model.folderViewRevision)
  }
}
