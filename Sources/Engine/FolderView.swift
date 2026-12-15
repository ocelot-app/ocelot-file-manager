import Foundation

/// How one folder is shown: view mode, icon size, sort and the
/// list's columns. Plain data; the browser knows what the strings mean.
/// Stored per folder as JSON, so everything read back is sanitized first.
public struct FolderView: Codable, Equatable, Sendable {
  /// The list's columns: which are shown, in what order, how wide.
  public struct Columns: Codable, Equatable, Sendable {
    /// The user's choices; a column absent here has its default visibility.
    public var visibility: [String: Bool]
    /// Ids in the order the user arranged them; others follow in their natural order.
    public var order: [String]
    /// Each column's share of the list's width (0.01…1), Name included.
    public var widths: [String: Double]

    public init(
      visibility: [String: Bool] = [:], order: [String] = [], widths: [String: Double] = [:]
    ) {
      self.visibility = visibility
      self.order = order
      self.widths = widths
    }
  }

  /// A view mode name ("list", "gridMedium", …).
  public var mode: String
  /// Icon side in points for the icon views; 0 = the mode's own.
  public var iconSide: Double
  /// A sort field name, or "plugin:<column id>" for a plugin column.
  public var sortField: String
  public var ascending: Bool
  public var columns: Columns

  public init(
    mode: String, iconSide: Double, sortField: String, ascending: Bool, columns: Columns = Columns()
  ) {
    self.mode = mode
    self.iconSide = iconSide
    self.sortField = sortField
    self.ascending = ascending
    self.columns = columns
  }

  // MARK: Limits

  /// Columns remembered at most: plugins come and go, a stored view must not grow forever.
  public static let maxColumns = 100
  /// Ids longer than this are dropped (plugin column ids come from manifests).
  public static let maxIDLength = 200
  /// A stored width outside this share of the list is dropped.
  public static let shareRange: ClosedRange<Double> = 0.01...1
  /// Mode and sort names longer than this are not ours.
  static let maxNameLength = 220

  /// A copy within the limits: oversized lists cut, unusable values dropped.
  /// Applied to everything read back from storage before anyone sees it.
  public func sanitized() -> FolderView {
    var copy = self
    if mode.count > Self.maxNameLength { copy.mode = "" }
    if sortField.count > Self.maxNameLength { copy.sortField = "" }
    if !iconSide.isFinite || iconSide < 0 { copy.iconSide = 0 }
    copy.columns = columns.sanitized()
    return copy
  }

  static func isStorableID(_ id: String) -> Bool {
    !id.isEmpty && id.count <= maxIDLength
  }
}

extension FolderView.Columns {
  func sanitized() -> FolderView.Columns {
    var seen = Set<String>()
    let order = order.filter { FolderView.isStorableID($0) && seen.insert($0).inserted }
    let visibility = visibility.filter { FolderView.isStorableID($0.key) }
    let widths = widths.filter { entry in
      FolderView.isStorableID(entry.key) && entry.value.isFinite
        && FolderView.shareRange.contains(entry.value)
    }
    return FolderView.Columns(
      visibility: Self.capped(visibility), order: Array(order.prefix(FolderView.maxColumns)),
      widths: Self.capped(widths))
  }

  /// At most `maxColumns` entries, the same ones every time (by id).
  static func capped<Value>(_ values: [String: Value]) -> [String: Value] {
    guard values.count > FolderView.maxColumns else { return values }
    let kept = values.keys.sorted().prefix(FolderView.maxColumns)
    var result: [String: Value] = [:]
    for key in kept { result[key] = values[key] }
    return result
  }
}

/// Which folder a path is now: a renamed or moved folder keeps its volume and
/// file id, a folder replaced by another one at the same path does not.
public struct FolderIdentity: Equatable, Sendable {
  public var volume: String
  public var fileID: Int64

  public init(volume: String, fileID: Int64) {
    self.volume = volume
    self.fileID = fileID
  }

  /// Nil for anything that is not a local folder on disk. Reads two resource
  /// values (a stat): never on the main actor, never on a network volume.
  public static func probe(_ url: URL) -> FolderIdentity? {
    guard url.isFileURL else { return nil }
    let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .fileIdentifierKey, .isDirectoryKey]
    guard let values = try? DirectoryLoader.enumerable(url).resourceValues(forKeys: keys),
      values.isDirectory == true, let volume = values.volumeUUIDString,
      let fileID = values.fileIdentifier
    else { return nil }
    return FolderIdentity(volume: volume, fileID: Int64(bitPattern: fileID))
  }
}
