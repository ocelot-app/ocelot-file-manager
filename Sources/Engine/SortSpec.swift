import Foundation

public enum SortField: String, Codable, Sendable, CaseIterable {
  case name, size, dateModified, kind, tags
  case dateCreated, dateAdded, dateAccessed, owner
}

/// Sorting rules for a listing. `dirsFirst` is a separate partition applied
/// before the column comparator (packages count as files: they open, they are
/// not entered).
public struct SortSpec: Hashable, Codable, Sendable {
  public var field: SortField
  public var ascending: Bool
  public var dirsFirst: Bool

  public init(field: SortField = .name, ascending: Bool = true, dirsFirst: Bool = true) {
    self.field = field
    self.ascending = ascending
    self.dirsFirst = dirsFirst
  }

  /// `folderSizes`: computed deep sizes by item id, so folders take
  /// part in a size sort; folders without one sort below every real size.
  public func sorted(_ items: [FileItem], folderSizes: [FileItem.ID: Int64] = [:]) -> [FileItem] {
    if dirsFirst {
      let dirs = items.filter(\.sortsAsFolder)
      let files = items.filter { !$0.sortsAsFolder }
      return sortedByField(dirs, folderSizes) + sortedByField(files, folderSizes)
    }
    return sortedByField(items, folderSizes)
  }

  private func sortedByField(_ items: [FileItem], _ folderSizes: [FileItem.ID: Int64]) -> [FileItem]
  {
    items.sorted { a, b in
      let primary = compare(a, b, folderSizes)
      if primary != .orderedSame {
        return ascending ? primary == .orderedAscending : primary == .orderedDescending
      }
      // Stable, direction-independent tiebreak so equal keys keep a natural order.
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }

  private func compare(_ a: FileItem, _ b: FileItem, _ folderSizes: [FileItem.ID: Int64])
    -> ComparisonResult
  {
    switch field {
    case .name:
      return a.name.localizedStandardCompare(b.name)
    case .size:
      return Self.order(Self.sizeKey(a, folderSizes), Self.sizeKey(b, folderSizes))
    case .dateModified:
      return Self.order(a.modified ?? .distantPast, b.modified ?? .distantPast)
    case .kind:
      return a.kindDescription.localizedStandardCompare(b.kindDescription)
    case .tags:
      return Self.compareTags(FinderTags.textTags(a.tagNames), FinderTags.textTags(b.tagNames))
    case .dateCreated:
      return Self.order(a.created ?? .distantPast, b.created ?? .distantPast)
    case .dateAdded:
      return Self.order(a.details.added ?? .distantPast, b.details.added ?? .distantPast)
    case .dateAccessed:
      return Self.order(a.details.accessed ?? .distantPast, b.details.accessed ?? .distantPast)
    case .owner:
      return (a.details.owner ?? "").localizedStandardCompare(b.details.owner ?? "")
    }
  }

  /// Items with text tags come before the rest (ascending), then by their tag
  /// names in order, so items sharing a first tag end up next to each other.
  /// Colour tags are left out: the Tags column does not show them.
  private static func compareTags(_ a: [String], _ b: [String]) -> ComparisonResult {
    switch (a.isEmpty, b.isEmpty) {
    case (true, true): return .orderedSame
    case (true, false): return .orderedDescending
    case (false, true): return .orderedAscending
    case (false, false): return tagsText(a).localizedStandardCompare(tagsText(b))
    }
  }

  /// "Red, Work": how a tag list reads in the Tags column and sorts.
  public static func tagsText(_ tags: [String]) -> String {
    tags.joined(separator: ", ")
  }

  /// Directories (and links to them) without a computed size sort as -1, below/above every real size.
  private static func sizeKey(_ item: FileItem, _ folderSizes: [FileItem.ID: Int64]) -> Int64 {
    if item.isLinkToFolder { return -1 }
    return item.isDirectory ? (folderSizes[item.id] ?? -1) : (item.size ?? 0)
  }

  private static func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
    if a < b { return .orderedAscending }
    if a > b { return .orderedDescending }
    return .orderedSame
  }
}
