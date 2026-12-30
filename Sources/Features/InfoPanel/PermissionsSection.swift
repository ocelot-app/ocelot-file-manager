import SwiftUI

/// Properties ▸ Flags and Sharing & Permissions for `targets`:
/// one item, several, or the folder the pane shows. Laid out as a Name /
/// Privilege table; a module may add tools (SharingPermissionsTools).
/// Every edit is a draft; one bar under both sections applies or resets it.
/// The panel owns `editor` so its top grid can show the mode too.
struct PermissionsSections: View {
  @Bindable var pane: PaneModel
  let targets: [URL]
  let editor: PermissionsEditor

  private var reloadKey: String {
    "\(targets.map(\.path).joined(separator: "\u{0}"))|\(pane.permissionsVersion)|\(pane.itemsVersion)"
  }

  /// Asked of the items: a sidebar row may be on another volume than the pane.
  private var isOnNetwork: Bool { pane.isOnNetwork(targets) }

  var body: some View {
    // A VStack, not a Group: before the first load there is nothing to show,
    // and an empty Group never appears, so its `.task` would never start the load.
    VStack(alignment: .leading, spacing: 14) {
      if !editor.permissions.isEmpty {
        let preview = PermissionsSummary(editor.previews)
        let isEditable = preview.canChange && !isOnNetwork && !pane.isMutating
        Divider()
        FlagsSection(
          isOnNetwork: isOnNetwork, editor: editor, summary: preview, isEditable: isEditable)
        Divider()
        SharingPermissionsSection(pane: pane, editor: editor, isEditable: isEditable)
        PendingChangesBar(pane: pane, editor: editor, isEditable: isEditable)
      } else if let failure = editor.failure {
        Divider()
        Text(failure).font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: reloadKey) { await editor.load(targets) }
    .onChange(of: targets) { editor.draft.reset() }  // a draft belongs to the items it was made for
  }
}

/// "2 changes · Reset · Apply · lock" under Flags and Sharing & Permissions — outside
/// the collapsible section, so an edit is never pending out of sight. Apply
/// lists the changes and asks first.
private struct PendingChangesBar: View {
  let pane: PaneModel
  let editor: PermissionsEditor
  let isEditable: Bool
  @State private var confirming = false

  var body: some View {
    let lines = editor.draft.changeLines(for: editor.permissions)
    HStack(spacing: 8) {
      Text(Self.count(lines.count))
        .foregroundStyle(lines.isEmpty ? Color.secondary : Color.accentColor)
      Spacer()
      Button("Reset") { editor.draft.reset() }
        .disabled(lines.isEmpty && editor.draft.refusal == nil)
      Button("Apply") { confirming = true }
        // no Return shortcut: Return opens files in the list
        .disabled(lines.isEmpty || !isEditable)
      // The lock: unlocking with an administrator password needs the privileged helper.
      let canChange = editor.permissions.allSatisfy(\.canChange)
      Image(systemName: canChange ? "lock.open.fill" : "lock.fill")
        .foregroundStyle(.secondary)
        .help(
          canChange
            ? String(localized: "You can make changes.")
            : PermissionsReadOnlyReason.text(
              isOnReadOnlyDisk: editor.permissions.contains(where: \.isOnReadOnlyDisk)))
    }
    .font(.callout)
    .controlSize(.small)
    .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
      Button("Apply") { pane.applyDraft(editor.draft, to: editor.permissions) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(lines.joined(separator: "\n"))
    }
  }

  static func count(_ changes: Int) -> String {
    switch changes {
    case 0: return String(localized: "No changes")
    case 1: return String(localized: "1 change")
    default: return String(localized: "\(changes) changes")
    }
  }

  private var confirmTitle: String {
    if editor.permissions.count == 1, let name = editor.permissions.first?.url.lastPathComponent {
      return String(localized: "Apply these changes to “\(NameDirection.isolated(name))”?")
    }
    return String(localized: "Apply these changes to \(editor.permissions.count) items?")
  }
}

/// "rw-r--r-- (644)" in the panel's top grid, in the accent colour while an
/// edit below would change it; "Mixed" when the items disagree.
struct ModeValue: View {
  let editor: PermissionsEditor

  var body: some View {
    let summary = PermissionsSummary(editor.previews)
    Text(summary.modeDescription ?? String(localized: "Mixed"))
      .monospaced()
      .textSelection(.enabled)
      .foregroundStyle(
        editor.draft.isModePending(in: editor.permissions) ? Color.accentColor : Color.primary
      )
      .help(
        editor.draft.isModePending(in: editor.permissions)
          ? String(localized: "Not applied yet") : "")
  }
}

/// Why the controls are disabled, under the section title.
struct PermissionsReadOnlyReason: View {
  let isOnNetwork: Bool
  let canChange: Bool
  let isOnReadOnlyDisk: Bool

  static func text(isOnReadOnlyDisk: Bool) -> String {
    isOnReadOnlyDisk
      ? String(localized: "The disk is read-only.")
      : String(localized: "Only the owner can change permissions.")
  }

  var body: some View {
    if isOnNetwork {
      Text("Shown as the server reports them; change them on the server.").font(.caption)
        .foregroundStyle(.secondary)
    } else if !canChange {
      Text(Self.text(isOnReadOnlyDisk: isOnReadOnlyDisk)).font(.caption)
        .foregroundStyle(.secondary)
    }
  }
}

/// Hidden / Locked / Hide extension, edited into the draft (applied with Apply).
private struct FlagsSection: View {
  let isOnNetwork: Bool
  let editor: PermissionsEditor
  let summary: PermissionsSummary
  let isEditable: Bool

  var body: some View {
    Text("Flags").font(.subheadline.bold())
    PermissionsReadOnlyReason(
      isOnNetwork: isOnNetwork, canChange: summary.canChange,
      isOnReadOnlyDisk: summary.isOnReadOnlyDisk)
    // One row while it fits, else one per line: checkboxes never shrink, and
    // a row wider than the panel spills over the file area beside it.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) { checkboxes }
      VStack(alignment: .leading, spacing: 6) { checkboxes }
    }
  }

  @ViewBuilder private var checkboxes: some View {
    flag(.hidden, "Hidden")
    flag(.locked, "Locked")
    MixedStateCheckbox(
      title: String(localized: "Hide extension"), state: summary.hidesExtension,
      isEnabled: isEditable,
      isPending: editor.draft.isHideExtensionPending(in: editor.permissions)
    ) { on in
      editor.draft.setHidesExtension(on)
    }
  }

  private func flag(_ flag: FileFlags, _ title: LocalizedStringResource) -> some View {
    MixedStateCheckbox(
      title: String(localized: title), state: summary.flag(flag), isEnabled: isEditable,
      isPending: editor.draft.isFlagPending(flag, in: editor.permissions)
    ) { on in
      editor.draft.setFlag(flag, on: on)
    }
  }
}
