import Foundation

/// Inode-based handle to a file-system object. Resolves to the CURRENT path
/// after the item (or any ancestor) is renamed or moved on the same volume —
/// a file bookmark, the system's handle that survives renames.
public struct FileReference: Sendable {
  private let bookmark: Data
  public let originalURL: URL

  public init?(url: URL) {
    guard let data = try? url.standardizedFileURL.bookmarkData(options: [.minimalBookmark]) else {
      return nil
    }
    bookmark = data
    originalURL = url.standardizedFileURL
  }

  /// Current location, or nil when the item no longer exists.
  public func resolve() -> URL? {
    var stale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
        relativeTo: nil, bookmarkDataIsStale: &stale)
    else { return nil }
    let standardized = url.standardizedFileURL
    guard FileManager.default.fileExists(atPath: standardized.path) else { return nil }
    return standardized
  }

  /// Items inside a Trash folder count as gone for navigation purposes.
  public static func isInTrash(_ url: URL) -> Bool {
    url.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
  }
}
