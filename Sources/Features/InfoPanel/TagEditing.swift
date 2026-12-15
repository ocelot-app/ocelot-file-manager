import Foundation

/// Rules for tags typed or picked in Properties: what a valid name is, what
/// to suggest, and the short list of recently used tags.
enum TagEditing {
  /// The system accepts longer names, but nothing readable is longer than this.
  static let maxNameLength = 255
  /// Recently used tags kept for suggestions.
  static let maxRecent = 20

  /// A usable tag name, or nil. Line breaks are refused: the tag attribute
  /// stores "name\ncolour", so a typed newline would invent a colour.
  static func validName(_ text: String) -> String? {
    let name = text.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty, name.count <= maxNameLength, name.rangeOfCharacter(from: .newlines) == nil
    else { return nil }
    return name
  }

  /// Recently used tags first, then tags seen in the folder, matching `query`
  /// anywhere (case-insensitive). Tags the item has and the colour tags (they
  /// have their own row) are left out; each name once.
  static func suggestions(query: String, recent: [String], listed: [String], set: [String])
    -> [String]
  {
    let wanted = query.trimmingCharacters(in: .whitespaces)
    let excluded = Set((set + TagService.standardTags).map { $0.lowercased() })
    var seen = Set<String>()
    var result: [String] = []
    for tag in recent
      + listed.sorted(using: KeyPathComparator(\.self, comparator: .localizedStandard))
    {
      let key = tag.lowercased()
      guard !excluded.contains(key), seen.insert(key).inserted else { continue }
      if wanted.isEmpty || tag.localizedCaseInsensitiveContains(wanted) { result.append(tag) }
    }
    return result
  }

  /// `tag` moves to the front of the recent list, which stays short.
  static func remembering(_ tag: String, in recent: [String]) -> [String] {
    Array(([tag] + forgetting(tag, in: recent)).prefix(maxRecent))
  }

  /// `recent` without `tag` (any letter case). Files keep the tag.
  static func forgetting(_ tag: String, in recent: [String]) -> [String] {
    recent.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
  }

  static func contains(_ tag: String, in recent: [String]) -> Bool {
    recent.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
  }
}
