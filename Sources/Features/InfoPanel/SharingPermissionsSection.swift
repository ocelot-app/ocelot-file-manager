import SwiftUI

/// Sharing & Permissions: what you may do, a Name / Privilege
/// table, then a module's tools and the lock. Edits wait in the draft; the bar
/// under the sections (PendingChangesBar) applies or resets them.
struct SharingPermissionsSection: View {
  @Bindable var pane: PaneModel
  let editor: PermissionsEditor
  let isEditable: Bool
  @Environment(ProExtensions.self) private var proExtensions
  @State private var selectedRowID: String?

  private var permissions: [FilePermissions] { editor.permissions }
  private var draft: PermissionsDraft { editor.draft }

  var body: some View {
    let rows = SharingRow.rows(for: permissions, draft: draft)
    CollapsibleSection("Sharing & Permissions:", storageKey: AppSettings.Key.permissionsExpanded) {
      VStack(alignment: .leading, spacing: 8) {
        if let line = SharingRow.accessSummary(permissions) { Text(line) }
        PermissionsReadOnlyReason(
          isOnNetwork: pane.isOnNetwork(permissions.map(\.url)),
          canChange: permissions.allSatisfy(\.canChange),
          isOnReadOnlyDisk: permissions.contains(where: \.isOnReadOnlyDisk))
        SharingTable(
          rows: rows, pending: SharingRow.pendingIDs(for: permissions, draft: draft),
          selection: $selectedRowID, isEditable: isEditable,
          editsACL: toolsContext(rows) != nil
        ) { level, row in set(level, row: row, rows: rows) }
        if let refusal = draft.refusal {
          Label(refusal, systemImage: "exclamationmark.triangle.fill").font(.caption)
            .foregroundStyle(.orange)
        }
        bottomBar(rows)
      }
      .padding(.top, 6)
    }
  }

  /// A module's tools work on one item at a time (ACL entries do not line up across items).
  private func toolsContext(_ rows: [SharingRow]) -> SharingToolsContext? {
    guard proExtensions.sharingTools != nil, permissions.count == 1, let only = permissions.first
    else {
      return nil
    }
    return SharingToolsContext(
      pane: pane, permissions: only, draft: draft,
      selectedRow: rows.first { $0.id == selectedRowID },
      clearSelection: { selectedRowID = nil }, isEditable: isEditable)
  }

  private func set(_ level: AccessLevel, row: SharingRow, rows: [SharingRow]) {
    switch row.subject {
    case .posix(let owner):
      draft.setLevel(level, for: owner, of: permissions)
    case .acl(let index):
      guard let context = toolsContext(rows) else { return }
      proExtensions.sharingTools?.setLevel(level, ofEntry: index, in: context)
    }
  }

  /// A module's tools under the table; without a module, nothing.
  @ViewBuilder
  private func bottomBar(_ rows: [SharingRow]) -> some View {
    if let tools = proExtensions.sharingTools, let context = toolsContext(rows) {
      HStack(spacing: 8) {
        tools.controls(context)
        Spacer()
      }
      .controlSize(.small)
    }
  }
}

/// The table: a header, one row per principal with alternating
/// backgrounds, empty rows below so the table keeps its height.
private struct SharingTable: View {
  let rows: [SharingRow]
  /// Rows that differ from what is on disk (shown in the accent colour).
  let pending: Set<String>
  @Binding var selection: String?
  let isEditable: Bool
  /// With a module's tools ACL rows get a level menu; otherwise they are read-only.
  let editsACL: Bool
  let set: (AccessLevel, SharingRow) -> Void

  /// At least this many rows are shown: the table does not jump as entries come and go.
  private static let minimumRows = 5
  private static let rowHeight: CGFloat = 24
  static let privilegeWidth: CGFloat = 130

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Text("Name").frame(maxWidth: .infinity, alignment: .leading)
        Divider().frame(height: 14).padding(.horizontal, 6)
        Text("Privilege").frame(width: Self.privilegeWidth, alignment: .leading)
      }
      .font(.callout.bold())
      .padding(.horizontal, 8)
      .frame(height: Self.rowHeight + 4)
      Divider()
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        SharingRowView(
          row: row, isEditable: isEditable && (!row.isACL || editsACL),
          isPending: pending.contains(row.id),
          set: { set($0, row) }
        )
        .frame(height: Self.rowHeight)
        .background(background(for: row.id, index: index))
        .contentShape(Rectangle())
        .onTapGesture { selection = row.id }
      }
      ForEach(rows.count..<max(rows.count, Self.minimumRows), id: \.self) { index in
        Color.clear.frame(height: Self.rowHeight).background(background(for: nil, index: index))
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
  }

  private func background(for id: String?, index: Int) -> Color {
    if let id, id == selection { return Color.accentColor.opacity(0.25) }
    return index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04)
  }
}

private struct SharingRowView: View {
  let row: SharingRow
  let isEditable: Bool
  let isPending: Bool
  let set: (AccessLevel) -> Void

  var body: some View {
    HStack(spacing: 0) {
      Label {
        Text(row.name).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(isPending ? Color.accentColor : Color.primary)
      } icon: {
        Image(systemName: row.isGroup ? "person.2.fill" : "person.crop.circle")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      privilege.frame(width: SharingTable.privilegeWidth + 13, alignment: .leading)
    }
    .font(.callout)
    .padding(.horizontal, 8)
  }

  /// A menu even for "Custom" / "Mixed" Unix rows: choosing a level fixes them.
  /// Custom ACL entries (deny, hand-made rights) are only shown, never rewritten.
  @ViewBuilder
  private var privilege: some View {
    if row.isACL, row.level == nil {
      Text("Custom").foregroundStyle(.secondary)
    } else if isEditable {
      Menu(row.level?.title ?? row.unknownTitle) {
        ForEach(AccessLevel.allCases) { level in
          Button(level.title) { set(level) }
        }
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .tint(isPending ? Color.accentColor : nil)
      .foregroundStyle(isPending ? Color.accentColor : Color.primary)
    } else {
      Text(row.level?.title ?? row.unknownTitle).foregroundStyle(.secondary)
    }
  }
}
