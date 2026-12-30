import SwiftUI

struct FolderInfo: View {
  @Bindable var pane: PaneModel
  @State private var permissions = PermissionsEditor()

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Image(nsImage: IconProvider.icon(for: pane.currentURL, isFolder: true)).resizable().frame(
          width: 48, height: 48)
        VStack(alignment: .leading) {
          Text(NameDirection.plain(pane.title)).font(.headline)
          if let kind = InfoPanelText.locationKind(of: pane.currentURL) {
            Text(kind).foregroundStyle(.secondary)
          }
          if PlaceURL.place(of: pane.currentURL) != .airDrop {
            Text("\(pane.items.count) items").foregroundStyle(.secondary)
          }
        }
      }
      if let address = LocationText.address(of: pane.currentURL) {
        Text(address).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
      }
      if !permissions.permissions.isEmpty {
        ModeLine(editor: permissions)
      }
      if pane.isVolumeRoot, let total = pane.totalSpace, let free = pane.freeSpace, total > 0 {
        Divider()
        Text("Capacity").font(.subheadline.bold())
        let used = Double(total - free) / Double(total)
        CapacityBar(used: used)
          .frame(height: 6)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
          GridRow {
            Text("Used").foregroundStyle(.secondary)
            Text(Formatters.fileSize.string(fromByteCount: total - free))
          }
          GridRow {
            Text("Available").foregroundStyle(.secondary)
            Text(Formatters.fileSize.string(fromByteCount: free))
          }
          GridRow {
            Text("Total").foregroundStyle(.secondary)
            Text(Formatters.fileSize.string(fromByteCount: total))
          }
        }
        .font(.callout)
      }
      if pane.currentURL.isFileURL {
        PermissionsSections(pane: pane, targets: [pane.currentURL], editor: permissions)
      }
    }
  }
}

/// "Mode  rw-r--r-- (644)" outside a grid (several items, the folder on screen).
struct ModeLine: View {
  let editor: PermissionsEditor

  var body: some View {
    HStack(spacing: 10) {
      Text("Mode").foregroundStyle(.secondary)
      ModeValue(editor: editor)
    }
    .font(.callout)
  }
}
