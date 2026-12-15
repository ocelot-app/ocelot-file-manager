import Foundation

/// Finder tags via the `tagNames` resource value (read and write).
/// Writing can fail on read-only volumes — callers surface the error, never crash.
enum TagService {
  static let standardTags = FinderTags.colourNames

  /// Throws when the tags cannot be read: a caller that wrote `[]` back on a
  /// transient failure would erase every tag of the file.
  static func read(_ url: URL) throws -> [String] {
    try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
  }

  static func write(_ url: URL, tags: [String]) throws {
    // The Swift `URLResourceValues.tagNames` setter is macOS 26+; the NSURL
    // resource-value API has written tags since 10.9 and keeps Finder in sync.
    try (url as NSURL).setResourceValue(tags as NSArray, forKey: .tagNamesKey)
  }
}
