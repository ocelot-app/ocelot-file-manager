import SwiftUI

/// The sheet on the first window while Full Disk Access is missing: what the access
/// gives, how to grant it, and an equal way to go on without it (an unknown
/// developer asking for the whole disk must be easy to refuse). Opens by
/// itself until "Don't show this again" (`WelcomeGate`), and from Help ▸
/// Welcome to Ocelot.
struct WelcomeView: View {
  private static let width: CGFloat = 500

  @Environment(DiskAccessMonitor.self) private var access: DiskAccessMonitor?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openWindow) private var openWindow
  @AppStorage(AppSettings.Key.welcomeHidden) private var hidden = false

  private var granted: Bool { access?.hasFullDiskAccess == true }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Welcome to Ocelot").font(.largeTitle)
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Full Disk Access").font(.headline)
          Spacer()
          AccessStatus(granted: granted)
        }
        Label("macOS stops asking about each protected folder", systemImage: "checkmark")
        Label("Folder sizes appear in the list", systemImage: "checkmark")
        Label("Favorites can be imported from Finder", systemImage: "checkmark")
      }
      Text(
        "Ocelot works without it: macOS asks the first time you open Desktop, Documents or Downloads. Settings ▸ Access & Startup has this switch later."
      )
      .font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      // Said once up front: most actions can be undone, but not all of them.
      Text(
        "Keep a current backup of anything you cannot afford to lose: deleting permanently and changes on a server cannot be undone."
      )
      .font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      #if OCELOT_SELF_UPDATE
        Text(
          "Ocelot checks for updates daily. Turn this off in Settings ▸ General."
        )
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      #endif
      buttons
    }
    .padding(24)
    .frame(width: Self.width)
    .onAppear {
      Task { await access?.refresh() }
    }
  }

  /// Without the access both buttons weigh the same; once it is granted the
  /// window has nothing left to ask.
  @ViewBuilder private var buttons: some View {
    HStack {
      Toggle("Don't show this again", isOn: $hidden)
        .toggleStyle(.checkbox)
        .controlSize(.regular)
      Spacer()
      if granted {
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      } else {
        Button("Not Now") { dismiss() }
          .keyboardShortcut(.cancelAction)
        // The guide takes over beside System Settings; this window has said its part.
        Button("Open System Settings…") {
          openWindow(id: AccessGuideView.windowID)
          WorkspaceService.openFullDiskAccessSettings()
          dismiss()
        }
      }
    }
    .controlSize(.large)
  }
}

/// A coloured dot and "Granted" / "Not granted", as Settings shows it.
struct AccessStatus: View {
  let granted: Bool

  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(granted ? Color.green : Color.orange).frame(width: 9, height: 9)
      Text(granted ? "Granted" : "Not granted")
    }
  }
}
