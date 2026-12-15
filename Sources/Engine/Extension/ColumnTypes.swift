import Foundation

public struct ColumnID: RawRepresentable, Hashable, Codable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(_ rawValue: String) { self.rawValue = rawValue }
}

/// What a plugin column's values are: the host sorts, aligns
/// and formats by it. Values of another type are refused, never guessed.
public enum ColumnType: String, Codable, Sendable, CaseIterable {
  /// Strings (numbers shown as text) — the 1.0 behaviour, the default.
  case text
  /// Numbers, right-aligned, sorted numerically.
  case number
  /// ISO-8601 strings, shown in the user's date format, sorted by time.
  case date
  /// Numbers of bytes, shown like the Size column.
  case size
  /// `{symbol, color}` values only.
  case badge
}

public struct ColumnSpec: Codable, Sendable, Equatable {
  public var id: ColumnID
  public var title: String
  public var width: Double
  /// Also overlay the value's symbol on the item's icon (list and grid).
  public var isBadge: Bool
  public var type: ColumnType
  /// Shown until the user hides it from the header menu.
  public var defaultVisible: Bool
  /// Files whose folder, when it changes, makes the column's values stale
  /// (`RefreshTrigger`); validated by the catalog.
  public var refreshWhenChanged: [String]

  public init(
    id: ColumnID, title: String, width: Double = 80, isBadge: Bool = false,
    type: ColumnType = .text, defaultVisible: Bool = true, refreshWhenChanged: [String] = []
  ) {
    self.id = id
    self.title = title
    self.width = width
    self.isBadge = isBadge
    self.type = type
    self.defaultVisible = defaultVisible
    self.refreshWhenChanged = refreshWhenChanged
  }

  private enum CodingKeys: String, CodingKey {
    case id, title, width, badge, type, defaultVisible, refreshWhenChanged
  }

  /// An unknown `type` fails the manifest (like an unknown permission): a
  /// plugin built for a newer host is refused, not shown wrongly.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(ColumnID.self, forKey: .id)
    title = try c.decode(String.self, forKey: .title)
    width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 80
    isBadge = try c.decodeIfPresent(Bool.self, forKey: .badge) ?? false
    type = try c.decodeIfPresent(ColumnType.self, forKey: .type) ?? .text
    defaultVisible = try c.decodeIfPresent(Bool.self, forKey: .defaultVisible) ?? true
    refreshWhenChanged = try c.decodeIfPresent([String].self, forKey: .refreshWhenChanged) ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(title, forKey: .title)
    try c.encode(width, forKey: .width)
    try c.encode(isBadge, forKey: .badge)
    try c.encode(type, forKey: .type)
    try c.encode(defaultVisible, forKey: .defaultVisible)
    if !refreshWhenChanged.isEmpty { try c.encode(refreshWhenChanged, forKey: .refreshWhenChanged) }
  }
}

/// A cell value delivered by a column provider. Codable so it can travel over
/// the tier-B JSON-RPC transport unchanged.
public enum ColumnValue: Codable, Sendable, Equatable {
  case text(String)
  case badge(symbol: String, colorName: String)  // SF Symbol + asset color
  /// Typed values (number / size and date columns), made by `typed(as:)`.
  case number(Double)
  case date(Date)
  case empty

  /// Sort key for plugin columns (missing/empty values sort last — see `isEmpty`).
  public var sortText: String {
    switch self {
    case .text(let text): return text
    case .badge(let symbol, _): return symbol
    case .number(let number): return Self.format(number)
    case .date(let date): return date.formatted(Self.iso8601Seconds)
    case .empty: return ""
    }
  }

  /// Order of two values of one column: numbers and dates by value, the rest
  /// by text the way names sort ("file2" before "file10").
  public func compare(_ other: ColumnValue) -> ComparisonResult {
    switch (self, other) {
    case (.number(let a), .number(let b)):
      return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case (.date(let a), .date(let b)):
      return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    default: return sortText.localizedStandardCompare(other.sortText)
    }
  }

  /// The value as `type` wants it, or nil when the plugin sent something
  /// else (the host then shows an empty cell and logs it). The wire carries
  /// strings, numbers (as text) and badges only; numbers and dates are made here.
  public func typed(as type: ColumnType) -> ColumnValue? {
    if case .empty = self { return .empty }
    switch (type, self) {
    case (.text, .text), (.text, .badge), (.badge, .badge):
      return self
    case (.number, .text(let text)), (.size, .text(let text)):
      guard let number = Double(text), number.isFinite else { return nil }
      if type == .size, number < 0 { return nil }
      return .number(number)
    case (.date, .text(let text)):
      return Self.date(fromISO8601: text).map(ColumnValue.date)
    default:
      return nil
    }
  }

  /// "2026-10-15T12:00:00Z", with or without fractional seconds, or a plain "2026-10-15".
  static func date(fromISO8601 text: String) -> Date? {
    for style in iso8601Accepted {
      if let date = try? style.parse(text) { return date }
    }
    return nil
  }

  /// Format styles are values: made once, shared by every cell and thread.
  private static let iso8601Seconds = Date.ISO8601FormatStyle()
  /// Fractional seconds first, so ".123" keeps its milliseconds.
  private static let iso8601Accepted = [
    Date.ISO8601FormatStyle(includingFractionalSeconds: true), iso8601Seconds,
    Date.ISO8601FormatStyle().year().month().day(),
  ]
  public var isEmpty: Bool { if case .empty = self { return true } else { return false } }

  /// A cell shows one line; the column cache holds 20 000 of them, so a
  /// plugin's text is cut here, for both tiers alike.
  public static let maxWireText = 1_024
  /// Symbol and colour names are short identifiers; a longer one is no name.
  public static let maxWireName = 64

  /// The loose shape a column provider returns per path, identical for both
  /// tiers: a string, a number (shown as text), `{symbol, color}` for a badge,
  /// or null/anything else for an empty cell.
  public init(wire value: JSONValue) {
    switch value {
    case .string(let text):
      self = .text(String(text.prefix(Self.maxWireText)))
    case .number(let number):
      self = .text(Self.format(number))
    case .object(let fields):
      guard let symbol = fields["symbol"]?.stringValue, symbol.count <= Self.maxWireName else {
        self = .empty
        return
      }
      let color = fields["color"]?.stringValue.flatMap { $0.count <= Self.maxWireName ? $0 : nil }
      self = .badge(symbol: symbol, colorName: color ?? "gray")
    default:
      self = .empty
    }
  }

  /// 3 → "3", 2.5 → "2.5" (no trailing ".0" for whole numbers).
  static func format(_ number: Double) -> String {
    if let integer = Int(exactly: number) { return String(integer) }
    return String(number)
  }

  private enum CodingKeys: String, CodingKey { case kind, text, symbol, colorName, number, date }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    switch try c.decode(String.self, forKey: .kind) {
    case "text":
      self = .text(try c.decode(String.self, forKey: .text))
    case "badge":
      self = .badge(
        symbol: try c.decode(String.self, forKey: .symbol),
        colorName: try c.decode(String.self, forKey: .colorName))
    case "number":
      self = .number(try c.decode(Double.self, forKey: .number))
    case "date":
      self = .date(try c.decode(Date.self, forKey: .date))
    case "empty":
      self = .empty
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .kind, in: c, debugDescription: "Unknown ColumnValue kind '\(other)'")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .text(let text):
      try c.encode("text", forKey: .kind)
      try c.encode(text, forKey: .text)
    case .badge(let symbol, let colorName):
      try c.encode("badge", forKey: .kind)
      try c.encode(symbol, forKey: .symbol)
      try c.encode(colorName, forKey: .colorName)
    case .number(let number):
      try c.encode("number", forKey: .kind)
      try c.encode(number, forKey: .number)
    case .date(let date):
      try c.encode("date", forKey: .kind)
      try c.encode(date, forKey: .date)
    case .empty:
      try c.encode("empty", forKey: .kind)
    }
  }
}
