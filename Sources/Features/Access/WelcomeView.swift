import SwiftUI

/// The sheet on the first window while Full Disk Access is missing: one
/// question in plain words, what saying yes gives, and an equal way to go on
/// without it (an unknown developer asking for the whole disk must be easy to
/// refuse). Below a rule, two things worth knowing once. Opens by itself until
/// "Don't show this again" (`WelcomeGate`), and from Help ▸ Welcome to Ocelot.
struct WelcomeView: View {
  private static let width: CGFloat = 500

  @Environment(DiskAccessMonitor.self) private var access: DiskAccessMonitor?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openWindow) private var openWindow
  @AppStorage(AppSettings.Key.welcomeHidden) private var hidden = false

  private var granted: Bool { access?.hasFullDiskAccess == true }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Welcome to Ocelot").font(.largeTitle)
      if granted {
        Text("Ocelot can open all your folders.").font(.title3.weight(.semibold))
        paragraph(
          "macOS will not ask about each protected folder, and the list shows how big every folder is. Change this in Settings ▸ Access & Startup."
        )
      } else {
        Text("Let Ocelot open all your folders?").font(.title3.weight(.semibold))
        paragraph(
          "macOS guards folders such as Desktop, Documents and Mail. With Full Disk Access, Ocelot opens them without asking each time and shows how big every folder is."
        )
        paragraph(
          "You can skip this: macOS will ask the first time you open such a folder. Change it later in Settings ▸ Access & Startup."
        )
        .foregroundStyle(.secondary)
      }
      Divider()
      goodToKnow
      buttons
    }
    .padding(24)
    .frame(width: Self.width)
    .onAppear {
      Task { await access?.refresh() }
    }
  }

  /// Said once up front: most actions can be undone, but not all of them;
  /// and the one request Ocelot makes by itself.
  private var goodToKnow: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Good to know").font(.headline)
      bullet(
        "Keep a backup of anything you cannot afford to lose: deleting permanently and changes on a server cannot be undone."
      )
      #if OCELOT_SELF_UPDATE
        bullet("Ocelot checks for updates once a day. Turn this off in Settings ▸ General.")
      #endif
    }
    .font(.callout)
  }

  private func paragraph(_ text: LocalizedStringKey) -> some View {
    Text(text).fixedSize(horizontal: false, vertical: true)
  }

  private func bullet(_ text: LocalizedStringKey) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(verbatim: "•")
      Text(text).fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(.secondary)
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
        Button("Allow in System Settings…") {
          openWindow(id: AccessGuideView.windowID)
          WorkspaceService.openFullDiskAccessSettings()
          dismiss()
        }
      }
    }
    .controlSize(.large)
    .padding(.top, 4)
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
