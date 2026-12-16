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
}

/// The app's changelog as the update window reads a release's notes. The file is written by hand:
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
}
