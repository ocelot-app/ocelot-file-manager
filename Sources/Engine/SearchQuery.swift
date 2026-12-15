import Foundation
import UniformTypeIdentifiers

public enum SearchMatchMode: String, CaseIterable, Codable, Sendable {
  case contains, glob, regex
  public var title: String {
    switch self {
    case .contains: return String(localized: "Plain Text")
    case .glob: return String(localized: "Glob")  // not offered in the UI; kept for saved queries
    case .regex: return String(localized: "Regex")
    }
  }
}

/// Where free text is matched: file names (our walk), document contents
/// (Spotlight), or both at once (union of the two engines).
public enum SearchField: String, CaseIterable, Codable, Sendable {
  case name, contents, everything
  public var title: String {
    switch self {
    case .name: return String(localized: "Name")
    case .contents: return String(localized: "Contents")
    case .everything: return String(localized: "Everything")
    }
  }
}

/// Which engine produced a hit (shown as a badge; grouping key).
public enum SearchMatchSource: String, Codable, Sendable, CaseIterable {
  case name, contents, both
  public var title: String {
    switch self {
    case .name: return String(localized: "Matched in name")
    case .contents: return String(localized: "Matched in contents")
    case .both: return String(localized: "Matched in name and contents")
    }
  }
}

/// How the query text splits into a name pattern and a content text.
/// `name:` / `content:` (or `contents:`) prefixes pin a token to one side and
/// turn the query into an intersection; quoted values keep their spaces.
public struct SearchParsedText: Equatable, Sendable {
  public var name = ""
  public var content = ""
  public var explicitName = false
  public var explicitContent = false
  public init() {}

  public static func parse(_ text: String, field: SearchField) -> SearchParsedText {
    var parsed = SearchParsedText()
    var free: [String] = []
    var names: [String] = []
    var contents: [String] = []
    for token in tokens(of: text) {
      if let value = strippingPrefix(from: token, among: namePrefixes) {
        if !value.isEmpty { names.append(value) }
        parsed.explicitName = true
      } else if let value = strippingPrefix(from: token, among: contentPrefixes) {
        if !value.isEmpty { contents.append(value) }
        parsed.explicitContent = true
      } else {
        free.append(token)
      }
    }
    let freeText = free.joined(separator: " ")
    parsed.name = names.joined(separator: " ")
    parsed.content = contents.joined(separator: " ")
    if !freeText.isEmpty {
      switch field {
      case .name: parsed.name = parsed.name.isEmpty ? freeText : parsed.name + " " + freeText
      case .contents:
        parsed.content = parsed.content.isEmpty ? freeText : parsed.content + " " + freeText
      case .everything:
        if parsed.name.isEmpty { parsed.name = freeText }
        if parsed.content.isEmpty { parsed.content = freeText }
      }
    }
    return parsed
  }

  static let namePrefixes = ["name:"]
  static let contentPrefixes = ["contents:", "content:"]

  /// The token without its prefix (case-insensitive), or nil when it has none.
  static func strippingPrefix(from token: String, among prefixes: [String]) -> String? {
    let lower = token.lowercased()
    guard let prefix = prefixes.first(where: { lower.hasPrefix($0) }) else { return nil }
    return String(token.dropFirst(prefix.count))
  }

  /// Whitespace-separated tokens; double quotes group words and are stripped
  /// (`content:"invoice total"` → one token `content:invoice total`).
  static func tokens(of text: String) -> [String] {
    var result: [String] = []
    var current = ""
    var quoted = false
    for ch in text {
      if ch == "\"" {
        quoted.toggle()
        continue
      }
      if ch.isWhitespace && !quoted {
        if !current.isEmpty {
          result.append(current)
          current = ""
        }
        continue
      }
      current.append(ch)
    }
    if !current.isEmpty { result.append(current) }
    return result
  }
}

/// Which engine(s) a query needs.
public enum SearchPlan: Equatable, Sendable {
  case name
  case contents
  /// Both engines; `intersect` = the hit must satisfy name AND content
  /// (explicit prefixes), otherwise the union of the two result sets.
  case both(intersect: Bool)
}

public enum SearchKind: String, CaseIterable, Codable, Sendable {
  case any, folders, documents, images, videos, audio, archives
  public var title: String {
    switch self {
    case .any: return String(localized: "Any Kind")
    case .folders: return String(localized: "Folders")
    case .documents: return String(localized: "Documents")
    case .images: return String(localized: "Images")
    case .videos: return String(localized: "Videos")
    case .audio: return String(localized: "Audio")
    case .archives: return String(localized: "Archives")
    }
  }
}

public enum SearchDate: String, CaseIterable, Codable, Sendable {
  case any, today, thisWeek, thisMonth, thisYear, olderThanYear
  public var title: String {
    switch self {
    case .any: return String(localized: "Any Date")
    case .today: return String(localized: "Today")
    case .thisWeek: return String(localized: "This Week")
    case .thisMonth: return String(localized: "This Month")
    case .thisYear: return String(localized: "This Year")
    case .olderThanYear: return String(localized: "Older Than a Year")
    }
  }
}

public enum SearchSize: String, CaseIterable, Codable, Sendable {
  case any, under1MB, from1To10MB, from10To100MB, from100MBTo1GB, over1GB
  public var title: String {
    switch self {
    case .any: return String(localized: "Any Size")
    case .under1MB: return String(localized: "< 1 MB")
    case .from1To10MB: return String(localized: "1–10 MB")
    case .from10To100MB: return String(localized: "10–100 MB")
    case .from100MBTo1GB: return String(localized: "100 MB – 1 GB")
    case .over1GB: return String(localized: "> 1 GB")
    }
  }

  static let mb: Int64 = 1_000_000
  public var range: ClosedRange<Int64>? {
    switch self {
    case .any: return nil
    case .under1MB: return 0...(Self.mb - 1)
    case .from1To10MB: return Self.mb...(10 * Self.mb - 1)
    case .from10To100MB: return (10 * Self.mb)...(100 * Self.mb - 1)
    case .from100MBTo1GB: return (100 * Self.mb)...(1_000 * Self.mb - 1)
    case .over1GB: return (1_000 * Self.mb)...Int64.max
    }
  }
}

public struct SearchQuery: Hashable, Codable, Sendable {
  public var text: String
  public var field: SearchField
  public var matchMode: SearchMatchMode
  public var deep: Bool
  public var kind: SearchKind
  public var date: SearchDate
  public var size: SearchSize
  /// Finder tag names; non-empty → candidate must carry at least one of them.
  public var tags: Set<String>
  /// Opt-in: the walk also looks inside archives (≤ `maxSearchedArchiveSize`) it meets.
  public var includeArchives: Bool

  public init(
    text: String = "", field: SearchField = .name, matchMode: SearchMatchMode = .contains,
    deep: Bool = true,
    kind: SearchKind = .any, date: SearchDate = .any, size: SearchSize = .any,
    tags: Set<String> = [], includeArchives: Bool = false
  ) {
    self.text = text
    self.field = field
    self.matchMode = matchMode
    self.deep = deep
    self.kind = kind
    self.date = date
    self.size = size
    self.tags = tags
    self.includeArchives = includeArchives
  }

  /// Archives bigger than this are not opened by a search (a tgz has to be read whole).
  public static let maxSearchedArchiveSize: Int64 = 200 * 1_024 * 1_024

  private enum CodingKeys: String, CodingKey {
    case text, field, matchMode, deep, kind, date, size, tags, includeArchives
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    text = try c.decode(String.self, forKey: .text)
    field = try c.decodeIfPresent(SearchField.self, forKey: .field) ?? .name
    matchMode = try c.decode(SearchMatchMode.self, forKey: .matchMode)
    deep = try c.decode(Bool.self, forKey: .deep)
    kind = try c.decode(SearchKind.self, forKey: .kind)
    date = try c.decode(SearchDate.self, forKey: .date)
    size = try c.decode(SearchSize.self, forKey: .size)
    tags = try c.decode(Set<String>.self, forKey: .tags)
    includeArchives = try c.decodeIfPresent(Bool.self, forKey: .includeArchives) ?? false
  }

  public var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  public var isEmpty: Bool { trimmedText.isEmpty }

  public var parsed: SearchParsedText { SearchParsedText.parse(trimmedText, field: field) }
  /// Pattern the name matcher uses ("" = names are not filtered).
  public var namePattern: String { parsed.name }
  /// Text Spotlight looks for inside documents ("" = no content search).
  public var contentText: String { parsed.content }

  public var plan: SearchPlan {
    let p = parsed
    switch (!p.name.isEmpty, !p.content.isEmpty) {
    case (true, true): return .both(intersect: p.explicitName || p.explicitContent)
    case (false, true): return .contents
    default: return .name
    }
  }

  /// "Contains" with wildcards typed into it (`*.pdf`, `IMG_????.jpg`) is what
  /// users mean by glob — nobody names a file with a literal `*`. Explicit
  /// modes are left alone.
  public var effectiveMatchMode: SearchMatchMode {
    if matchMode == .contains, namePattern.contains(where: { $0 == "*" || $0 == "?" }) {
      return .glob
    }
    return matchMode
  }
}

public enum GlobTranslator {
  /// `*` → `.*`, `?` → `.`, everything else literal; anchored; case-insensitive at use.
  public static func regex(from glob: String) -> String {
    let escaped = NSRegularExpression.escapedPattern(for: glob)
    let translated = escaped.replacingOccurrences(of: "\\*", with: ".*")
      .replacingOccurrences(of: "\\?", with: ".")
    return "^" + translated + "$"
  }
}

/// Compiled predicate for one query. Invalid user regex → literal contains (never throws into UI).
public struct SearchMatcher: Sendable {
  /// A pattern this long is not a file-name search. Length does not bound the
  /// time a match takes (that is `matchTimeLimit`'s job).
  public static let maxPatternLength = 256
  /// One name's match gives up after this: a nested quantifier such as
  /// `(a*)*b` backtracks exponentially (40 s on a 28-letter name), and the
  /// walk can only be cancelled between names. A plain pattern takes microseconds.
  public static let matchTimeLimit: TimeInterval = 0.05

  public let query: SearchQuery
  private let regex: NSRegularExpression?
  private let literal: String
  private let dateRange: (from: Date?, to: Date?)

  /// `namePattern` overrides the query's own (Spotlight post-filter passes ""
  /// for a union, the pattern for an intersection).
  public init(
    query: SearchQuery, namePattern: String? = nil, now: Date = Date(),
    calendar: Calendar = .current
  ) {
    self.query = query
    // Precomposed (NFC) so a pattern typed on the keyboard matches names that
    // APFS/HFS+ store decomposed (NFD): "é" must equal "e\u{301}" in a regex.
    literal = (namePattern ?? query.namePattern).precomposedStringWithCanonicalMapping
    var compiled: NSRegularExpression?
    switch query.effectiveMatchMode {
    case .contains:
      compiled = nil
    case .glob:
      compiled = try? NSRegularExpression(
        pattern: GlobTranslator.regex(from: literal), options: [.caseInsensitive])
    case .regex where literal.count <= Self.maxPatternLength:
      compiled = try? NSRegularExpression(pattern: literal, options: [.caseInsensitive])
    case .regex:
      compiled = nil
    }
    regex = compiled
    dateRange = Self.dateRange(for: query.date, now: now, calendar: calendar)
  }

  /// True when the pattern could not be compiled and we fell back to "contains".
  public var usesLiteralFallback: Bool { query.effectiveMatchMode != .contains && regex == nil }

  public func matches(_ item: FileItem) -> Bool {
    matchesName(item.name) && matchesKind(item) && matchesDate(item) && matchesSize(item)
      && matchesTags(item)
  }

  public func matchesTags(_ item: FileItem) -> Bool {
    query.tags.isEmpty || !query.tags.isDisjoint(with: item.tagNames)
  }

  public func matchesName(_ name: String) -> Bool {
    if literal.isEmpty { return true }
    if let regex {
      return Self.firstMatch(of: regex, in: name.precomposedStringWithCanonicalMapping)
    }
    // Diacritics are ignored: "cafe" finds "Café", "resume" finds "résumé".
    return name.range(
      of: literal, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil
  }

  /// Whether `regex` matches `subject` within `matchTimeLimit`; a match that
  /// runs out of time counts as no match.
  static func firstMatch(of regex: NSRegularExpression, in subject: String) -> Bool {
    let deadline = Date().addingTimeInterval(matchTimeLimit)
    var found = false
    regex.enumerateMatches(
      in: subject, options: [.reportProgress], range: NSRange(subject.startIndex..., in: subject)
    ) { match, _, stop in
      if match != nil {
        found = true
        stop.pointee = true
      } else if Date() > deadline {
        stop.pointee = true
      }
    }
    return found
  }

  public func matchesKind(_ item: FileItem) -> Bool {
    switch query.kind {
    case .any: return true
    case .folders: return item.isNavigable
    case .documents:
      return !item.isDirectory && !item.isSymlink
        && !Self.conforms(item, to: [.image, .movie, .audio, .archive])
    case .images: return Self.conforms(item, to: [.image])
    case .videos: return Self.conforms(item, to: [.movie, .video])
    case .audio: return Self.conforms(item, to: [.audio])
    case .archives: return Self.conforms(item, to: [.archive])
    }
  }

  public func matchesDate(_ item: FileItem) -> Bool {
    guard query.date != .any else { return true }
    guard let modified = item.modified else { return false }
    if let from = dateRange.from, modified < from { return false }
    if let to = dateRange.to, modified >= to { return false }
    return true
  }

  public func matchesSize(_ item: FileItem) -> Bool {
    guard let range = query.size.range else { return true }
    guard !item.isDirectory, let size = item.size else { return false }
    return range.contains(size)
  }

  private static func conforms(_ item: FileItem, to types: [UTType]) -> Bool {
    guard let identifier = item.contentTypeIdentifier, let type = UTType(identifier) else {
      return false
    }
    return types.contains { type.conforms(to: $0) }
  }

  private static func dateRange(for date: SearchDate, now: Date, calendar: Calendar) -> (
    Date?, Date?
  ) {
    switch date {
    case .any: return (nil, nil)
    case .today: return (calendar.startOfDay(for: now), nil)
    case .thisWeek:
      return (calendar.dateInterval(of: .weekOfYear, for: now)?.start, nil)
    case .thisMonth:
      return (calendar.dateInterval(of: .month, for: now)?.start, nil)
    case .thisYear:
      return (calendar.dateInterval(of: .year, for: now)?.start, nil)
    case .olderThanYear:
      return (nil, calendar.date(byAdding: .year, value: -1, to: now))
    }
  }
}
