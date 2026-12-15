import SwiftUI

/// The release notes of this version and the ones before it, from the
/// CHANGELOG.md in the app: the public changelog, which a build phase copies
/// there (scripts/bundle-changelog.sh).
struct WhatsNewView: View {
  static let windowID = "whats-new"
  private static let contentSize = CGSize(width: 520, height: 560)

  /// A section ready to draw: the Markdown is parsed once, off the main actor.
  struct Section: Identifiable, Sendable {
    let id: Int
    let title: String
    let entries: [AttributedString]
  }

  @State private var sections: [Section]?

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(sections ?? []) { section in
            sectionView(section)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
      }
      if sections?.isEmpty == true {
        Text("The release notes could not be loaded.").foregroundStyle(.secondary).padding()
      }
      Divider()
      if let releases = AppIdentity.releasesURL {
        Link("All Releases", destination: releases).padding(10)
      }
    }
    .frame(width: Self.contentSize.width, height: Self.contentSize.height)
    .task { sections = await Self.load() }
  }

  private func sectionView(_ section: Section) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: section.title).font(.headline).padding(.top, 8)
      ForEach(section.entries.indices, id: \.self) { index in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(verbatim: "•")
          Text(section.entries[index]).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  static func load() async -> [Section] {
    guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md") else {
      NSLog("WhatsNewView: CHANGELOG.md is not in the bundle")
      return []
    }
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    return await Task.detached(priority: .utility) { () -> [Section] in
      do {
        return sections(from: try String(contentsOf: url, encoding: .utf8), version: version)
      } catch {
        NSLog("WhatsNewView: the release notes could not be read: %@", String(describing: error))
        return []
      }
    }.value
  }

  nonisolated static func sections(from changelog: String, version: String) -> [Section] {
    Changelog.whatsNew(in: changelog, version: version).enumerated().map { index, section in
      Section(id: index, title: section.title, entries: section.entries.map(styled))
    }
  }

  /// Backticks, links and bold as the file writes them; a line that is not
  /// valid Markdown still reads as text.
  nonisolated private static func styled(_ entry: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: entry, options: options)) ?? AttributedString(entry)
  }
}
