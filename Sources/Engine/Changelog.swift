import Foundation

/// One `## ` section of CHANGELOG.md.
public struct ChangelogSection: Equatable, Sendable {
  public let title: String
  /// One string per entry, with its Markdown inline markup.
  public let entries: [String]

  public init(title: String, entries: [String]) {
    self.title = title
    self.entries = entries
  }

  /// A release's heading starts with its version: `## 1.2.0 — 2026-12-01`.
  func isRelease(_ version: String) -> Bool {
    title.split(separator: " ").first.map(String.init) == version
  }
}

/// The app's changelog as What's New shows it. The file is written by hand:
/// `## ` opens a section, `- ` an entry, an indented line continues the entry
/// above it (the lines are wrapped for the editor, not for the reader).
public enum Changelog {
  public static func sections(in text: String) -> [ChangelogSection] {
    var sections: [ChangelogSection] = []
    var title: String?
    var entries: [String] = []
    func closeSection() {
      if let title { sections.append(ChangelogSection(title: title, entries: entries)) }
      entries = []
    }
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if raw.hasPrefix("## ") {
        closeSection()
        title = String(raw.dropFirst(3)).trimmingCharacters(in: .whitespaces)
      } else if title == nil || line.isEmpty {
        continue
      } else if raw.hasPrefix("- ") {
        entries.append(String(raw.dropFirst(2)).trimmingCharacters(in: .whitespaces))
      } else if let last = entries.indices.last, raw.first == " " {
        entries[last] += " " + line
      } else {
        entries.append(line)
      }
    }
    closeSection()
    return sections
  }

  /// The running version's section and the older ones below it, so notes on
  /// work still unreleased never reach a released build. A build ahead of its
  /// last release has no section of its own and shows everything.
  public static func whatsNew(in text: String, version: String) -> [ChangelogSection] {
    let all = sections(in: text)
    guard let own = all.firstIndex(where: { $0.isRelease(version) }) else { return all }
    return Array(all[own...])
  }
}
