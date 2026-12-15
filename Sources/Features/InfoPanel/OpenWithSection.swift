import SwiftUI

/// Properties ▸ "Open with:": the pop-up only picks an app (it
/// starts at the one that opens this file now); "Use for All …" makes the
/// picked app the default for every file of the type, system-wide (macOS may
/// ask to confirm). There is no per-file choice.
struct OpenWithSection: View {
  let pane: PaneModel
  let item: FileItem
  @State private var apps: [WorkspaceService.Application] = []
  @State private var current: URL?
  @State private var picked: URL?
  /// Pop-up tag for "Other…" (an app path never looks like this).
  private static let otherTag = "#other"

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Open with").font(.subheadline.bold())
      Picker("Open with", selection: selection) {
        ForEach(apps) { app in Text(app.name).tag(app.url.path) }
        Divider()
        Text("Other…").tag(Self.otherTag)
      }
      .labelsHidden()
      .disabled(apps.isEmpty)
      Button(PaneModel.changeAllTitle(for: item)) {
        if let picked { pane.changeAll(like: item, to: picked) }
      }
      .controlSize(.small)
      .disabled(picked == nil || picked == current || pane.isMutating)
      .help("Every file of this type opens with the chosen app, in Finder too. ⌘Z undoes it.")
    }
    .task(id: "\(item.id)#\(pane.isMutating)") { await reload() }
  }

  private var selection: Binding<String> {
    Binding(
      get: { picked?.path ?? "" },
      set: { chosen in
        guard chosen == Self.otherTag else {
          picked = URL(fileURLWithPath: chosen)
          return
        }
        Task {
          guard
            let app = await PanelService.chooseApplication(
              title: String(localized: "Choose an Application"))
          else { return }
          pick(app.standardizedFileURL)
        }
      })
  }

  /// An app from "Other…" joins the list, so the pop-up can show it.
  private func pick(_ app: URL) {
    if !apps.contains(where: { $0.url == app }) {
      apps.append(.init(url: app, name: WorkspaceService.displayName(of: app)))
    }
    picked = app
  }

  /// Reread after every change, off the main actor: for a file on a network
  /// volume Launch Services waits on the server. A newer item cancels the task.
  private func reload() async {
    let url = item.url
    let (found, now) = await Task.detached(priority: .userInitiated) {
      (WorkspaceService.applications(toOpen: url), WorkspaceService.currentApplication(for: url))
    }.value
    guard !Task.isCancelled, url == item.url else { return }
    apps = found
    current = now
    picked = now
  }
}
