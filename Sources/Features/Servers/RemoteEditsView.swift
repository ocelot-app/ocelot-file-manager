import SwiftUI

/// The window that lists files opened from a server whose changes the
/// server does not have yet, and what can be done about each. It opens by
/// itself when a copy is saved; Window ▸ Changes to Upload opens it any time.
struct RemoteEditsView: View {
  static let windowID = "server-changes"
  private static let width: CGFloat = 520

  @Environment(RemoteEdits.self) private var edits
  @Environment(\.dismissWindow) private var dismissWindow
  @AppStorage(AppSettings.Key.uploadsServerChanges) private var withoutAsking = false

  private var waitingCount: Int { edits.items.filter { $0.status == .changed }.count }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(
        "These files were opened from a server and saved on this Mac. The server does not have the changes until they are uploaded."
      )
      .fixedSize(horizontal: false, vertical: true)
      if edits.items.isEmpty {
        Text("Every change is on the server.").foregroundStyle(.secondary)
      } else {
        VStack(spacing: 0) {
          Divider()
          ForEach(edits.items) { item in
            RemoteEditRow(item: item, edits: edits)
            Divider()
          }
        }
      }
      HStack {
        Toggle("Upload changes without asking", isOn: $withoutAsking)
        Spacer()
        if waitingCount > 1 {
          Button("Upload All") { Task { await edits.uploadAllChanged() } }
        }
      }
    }
    .padding(20)
    .frame(width: Self.width)
    .onChange(of: withoutAsking) { _, isOn in
      if isOn { Task { await edits.uploadAllChanged() } }
    }
    // Nothing left to decide: the window has said its part.
    .onChange(of: edits.items.isEmpty) { _, isEmpty in
      if isEmpty { dismissWindow(id: Self.windowID) }
    }
  }
}

/// One changed file: where it belongs, what is known about it, what to do.
private struct RemoteEditRow: View {
  let item: RemoteEdits.Item
  let edits: RemoteEdits

  private static let verticalPadding: CGFloat = 8

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
        Text(verbatim: location).font(.caption).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
        status.font(.callout).foregroundStyle(statusStyle)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      actions
    }
    .padding(.vertical, Self.verticalPadding)
  }

  /// The server and the folder, as the breadcrumb would show them.
  private var location: String {
    (item.remote.host ?? "") + item.remote.deletingLastPathComponent().path
  }

  @ViewBuilder private var status: some View {
    switch item.status {
    case .changed: Text("Saved on this Mac, not uploaded yet.")
    case .uploading: Text("Uploading…")
    case .conflict:
      Text(
        "The file on the server was changed after you opened it. Replace puts your version in its place; Upload as Copy keeps both."
      )
    case .gone: Text("The file is no longer on the server. Upload puts it back.")
    case .failed(let reason): Text(verbatim: reason)
    }
  }

  private var statusStyle: AnyShapeStyle {
    switch item.status {
    case .conflict, .gone, .failed: return AnyShapeStyle(.orange)
    case .changed, .uploading: return AnyShapeStyle(.secondary)
    }
  }

  @ViewBuilder private var actions: some View {
    switch item.status {
    case .uploading: ProgressView().controlSize(.small)
    case .changed, .gone:
      Button("Upload") { Task { await edits.upload(item.id) } }
      more
    case .failed:
      Button("Try Again") { Task { await edits.upload(item.id) } }
      more
    case .conflict:
      VStack(alignment: .trailing) {
        Button("Upload as Copy") { Task { await edits.uploadAsCopy(item.id) } }
        Button("Replace", role: .destructive) { Task { await edits.upload(item.id) } }
      }
      more
    }
  }

  private var more: some View {
    Menu {
      Button("Show in Finder") { WorkspaceService.revealInFinder([item.local]) }
      Button("Move Changed Copy to Trash") { Task { await edits.discard(item.id) } }
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(Text("More"))
  }
}
