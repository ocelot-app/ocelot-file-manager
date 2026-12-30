import SwiftUI

/// The Software Update window: what the check found, the new version's
/// release notes, and the download's progress. Closing it stops whatever
/// was going on.
struct UpdateView: View {
  static let windowID = "software-update"
  private static let width: CGFloat = 460
  private static let notesHeight: CGFloat = 220

  @Environment(UpdateModel.self) private var model
  @Environment(\.dismissWindow) private var dismissWindow

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      content
      Divider()
      buttons
    }
    .padding(20)
    .frame(width: Self.width)
    .onDisappear { model.dismiss() }
  }

  @ViewBuilder private var content: some View {
    switch model.phase {
    case .idle, .checking:
      progressLine(Text("Checking for updates…"))
    case .upToDate:
      headline(
        Text("Ocelot is up to date"),
        detail: Text("Version \(model.currentVersion) is the newest."))
    case .available(let feed):
      offer(feed)
      if let blocker = model.blocker {
        Text(verbatim: blocker).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } else if model.needsAdministrator {
        Text(
          "Your account may not change Ocelot or the folder it is in, so macOS will ask for an administrator’s name and password."
        )
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    case .downloading(let feed, let received):
      offer(feed)
      ProgressView(value: Double(received), total: Double(feed.archive.size)) {
        Text(
          "Downloading: \(Formatters.byteCount(received)) of \(Formatters.byteCount(feed.archive.size))"
        )
      }
    case .verifying(let feed):
      offer(feed)
      progressLine(Text("Verifying the download…"))
    case .ready(let staged):
      offer(staged.feed)
      Text(
        "The new version is ready. Wait for the running file operations to finish, or cancel them, then install."
      )
      .fixedSize(horizontal: false, vertical: true)
    case .installing(let feed):
      offer(feed)
      progressLine(Text("Installing…"))
    case .checkFailed(let reason):
      headline(Text("Couldn’t check for updates"), detail: nil)
      Text(verbatim: reason).fixedSize(horizontal: false, vertical: true)
    case .failed(let reason):
      headline(Text("Ocelot was not updated"), detail: nil)
      Text(verbatim: reason).fixedSize(horizontal: false, vertical: true)
      Text("Nothing was changed. You can download the new version from the site.")
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var buttons: some View {
    HStack {
      Spacer()
      switch model.phase {
      case .idle, .checking, .upToDate, .checkFailed:
        Button("OK") { close() }.keyboardShortcut(.defaultAction)
      case .available:
        Button("Later") { close() }.keyboardShortcut(.cancelAction)
        if model.blocker == nil {
          Button("Install and Relaunch") { model.install() }.keyboardShortcut(.defaultAction)
        } else {
          downloadPageButton.keyboardShortcut(.defaultAction)
        }
      case .downloading, .verifying:
        Button("Cancel") { model.cancelDownload() }.keyboardShortcut(.cancelAction)
        Button("Install and Relaunch") {}.disabled(true)
      case .ready:
        Button("Later") { close() }.keyboardShortcut(.cancelAction)
        Button("Install and Relaunch") { model.install() }.keyboardShortcut(.defaultAction)
      case .installing:
        Button("Install and Relaunch") {}.disabled(true)
      case .failed:
        downloadPageButton
        Button("OK") { close() }.keyboardShortcut(.defaultAction)
      }
    }
  }

  @ViewBuilder private var downloadPageButton: some View {
    if let page = AppIdentity.downloadURL {
      Button("Open Download Page") {
        WorkspaceService.open(page)
        close()
      }
    }
  }

  private func close() { dismissWindow(id: Self.windowID) }

  private func offer(_ feed: UpdateFeed) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      headline(
        Text("Ocelot \(feed.version.description) is available"),
        detail: Text("You have version \(model.currentVersion)."))
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(Array(Self.entries(of: feed.notes).enumerated()), id: \.offset) { entry in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(verbatim: "•")
              Text(entry.element).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: Self.notesHeight)
    }
  }

  private func headline(_ title: Text, detail: Text?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      title.font(.headline)
      if let detail { detail.foregroundStyle(.secondary) }
    }
  }

  private func progressLine(_ title: Text) -> some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      title
    }
  }

  /// The notes are written like a changelog section: one entry per `- ` line.
  static func entries(of notes: String) -> [AttributedString] {
    Changelog.sections(in: "## notes\n" + notes).flatMap(\.entries).map(styled)
  }

  /// Backticks, links and bold as the file writes them; a line that is not
  /// valid Markdown still reads as text.
  nonisolated static func styled(_ entry: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: entry, options: options)) ?? AttributedString(entry)
  }
}
