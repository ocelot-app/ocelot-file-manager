import SwiftUI

/// What Install Plugin… found, shown before anything is put in place: the
/// plugin, the version it replaces and every permission it asks for.
struct PluginInstallSheet: View {
  let pending: PluginCatalog.PendingInstall
  let install: () -> Void
  let cancel: () -> Void

  private var manifest: PluginManifest { pending.manifest }
  private var isReplacing: Bool { !pending.replacedVersions.isEmpty }
  /// The manifest's name is the plugin's text: isolated, so a right-to-left
  /// name cannot reorder the sentence around it.
  private var name: String { NameDirection.isolated(manifest.name) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Install “\(name)”?").font(.headline)
      Text("Version \(manifest.version) · \(manifest.runtime.rawValue) · \(manifest.id)")
        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
      if let installed = pending.replacedVersions.first {
        replacementNote(installed)
      }
      permissionList
      if !manifest.columns.isEmpty {
        // A column is filled for every item of the folder without the user
        // picking anything, unlike a command, so the consent has to say so.
        Label(
          "It adds columns to the file list, so it sees the names and paths of the items in every folder where they are shown.",
          systemImage: "tablecells"
        )
        .font(.callout)
      }
      Group {
        if pending.staysEnabled {
          Text("It stays on: you allowed exactly these permissions for the installed version.")
        } else {
          Text("It is installed turned off. Turning it on grants the permissions above.")
        }
      }
      .font(.callout).foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        if isReplacing {
          Button("Replace", action: install).keyboardShortcut(.defaultAction)
        } else {
          Button("Install", action: install).keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(16)
    .frame(width: 480)
  }

  @ViewBuilder
  private func replacementNote(_ installed: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(
        "Replaces the installed version \(installed). Its settings and data are kept; the old folder goes to the Trash."
      )
      if manifest.version.compare(installed, options: .numeric) == .orderedAscending {
        Label(
          "This version is older than the installed one.", systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(.orange)
      }
    }
    .font(.callout)
  }

  @ViewBuilder
  private var permissionList: some View {
    if manifest.permissions.isEmpty {
      Text("It asks for no permissions.").font(.callout)
    } else {
      VStack(alignment: .leading, spacing: 6) {
        Text("It asks for these permissions:").font(.callout)
        ForEach(manifest.permissions, id: \.self) { wire in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            PermissionCapsule(wire: wire)
            Text(Permission(string: wire)?.summary ?? String(localized: "Unknown permission"))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}
