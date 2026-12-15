import SwiftUI

struct MultiItemInfo: View {
  @Bindable var pane: PaneModel
  let items: [FileItem]
  @State private var permissions = PermissionsEditor()

  var body: some View {
    let files = items.filter { !$0.isDirectory }
    let bytes = files.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
    VStack(alignment: .leading, spacing: 8) {
      Text("\(items.count) items").font(.headline)
      Text("\(files.count) files, \(items.count - files.count) folders").foregroundStyle(.secondary)
      Text("Files total \(Formatters.fileSize.string(fromByteCount: bytes))").foregroundStyle(
        .secondary)
      Text("Folder sizes are not included.").font(.caption).foregroundStyle(.tertiary)
      if !permissions.permissions.isEmpty {
        ModeLine(editor: permissions)
      }
    }
    // One change applies to the whole selection; a mixed checkbox shows disagreement.
    let onDisk = items.filter { $0.url.isFileURL && !$0.isSymlink }.map(\.url)
    if !onDisk.isEmpty {
      PermissionsSections(pane: pane, targets: onDisk, editor: permissions)
    }
  }
}
