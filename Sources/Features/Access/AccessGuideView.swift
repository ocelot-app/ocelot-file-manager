import SwiftUI

/// The helper that stays beside System Settings while the user turns Full
/// Disk Access on: a drawing of the pane with Ocelot's switch pointed out,
/// the app's icon to drag into the list when Ocelot is missing from it, and
/// a status that turns green the moment the access is there. The window
/// floats above other apps' windows (set where the scene is declared).
struct AccessGuideView: View {
  static let windowID = "access-guide"
  private static let width: CGFloat = 360
  /// System Settings does not tell Ocelot about the switch, and Ocelot stays
  /// in the background meanwhile: while this window is open the access is
  /// probed once a second, so the status answers without a click.
  private static let probeInterval: Duration = .seconds(1)

  @Environment(DiskAccessMonitor.self) private var access: DiskAccessMonitor?
  @Environment(\.dismissWindow) private var dismissWindow

  private var granted: Bool { access?.hasFullDiskAccess == true }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Turn on Ocelot").font(.title2.bold())
        Spacer()
        AccessStatus(granted: granted)
      }
      AccessPaneSketch(granted: granted)
      if granted {
        Text(
          "Full Disk Access is on. If macOS offers to quit and reopen Ocelot, choose Quit & Reopen."
        )
        .fixedSize(horizontal: false, vertical: true)
      } else {
        steps
        missingFromList
      }
      HStack {
        if !granted {
          Button("Open System Settings Again") { WorkspaceService.openFullDiskAccessSettings() }
        }
        Spacer()
        Button(granted ? "Done" : "Close") { dismissWindow(id: Self.windowID) }
          .keyboardShortcut(granted ? .defaultAction : .cancelAction)
      }
    }
    .padding(20)
    .frame(width: Self.width)
    .task { await probeWhileOpen() }
  }

  private var steps: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("1. In System Settings, find Ocelot File Manager in the list.")
      Text("2. Turn its switch on and confirm with your password or Touch ID.")
      Text("3. When macOS offers it, choose Quit & Reopen.")
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  /// A drag of the app bundle: the Full Disk Access list takes it like the
  /// "+" button's choice, without a file dialog to find the app in.
  private var missingFromList: some View {
    HStack(spacing: 10) {
      Image(nsImage: IconProvider.icon(for: Bundle.main.bundleURL))
        .resizable()
        .frame(width: 40, height: 40)
        .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
        .help("Drag into the Full Disk Access list")
      Text("Not in the list? Drag this icon into it.")
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func probeWhileOpen() async {
    while !Task.isCancelled {
      await access?.refresh()
      try? await Task.sleep(for: Self.probeInterval)
    }
  }
}

/// "Grant Full Disk Access…" everywhere it is offered: System Settings opens
/// on the right pane and the guide comes up beside it.
struct GrantAccessButton: View {
  let title: LocalizedStringKey
  @Environment(\.openWindow) private var openWindow

  init(_ title: LocalizedStringKey = "Grant Full Disk Access…") { self.title = title }

  var body: some View {
    Button(title) {
      openWindow(id: AccessGuideView.windowID)
      WorkspaceService.openFullDiskAccessSettings()
    }
  }
}
