import Foundation

/// Paths kept across launches: a plain file bookmark follows an item through
/// renames and moves on its volume; the path is kept for display when the
/// bookmark no longer resolves. Every call here touches the disk — run them
/// off the main actor.
public enum FileBookmarks {
  public struct Resolved: Equatable, Sendable {
    public var url: URL
    public var exists: Bool
    /// Not where it was because it is in a Trash; `exists` is false then.
    public var isInTrash = false
    public var bookmark: Data?
  }

  /// A real bookmark is a few kilobytes; anything bigger did not come from us.
  static let maxBookmarkBytes = 64 * 1_024

  public static func make(_ url: URL) -> Data? {
    guard url.isFileURL else { return nil }
    return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  /// Where the item is now. A bookmark that resolves to a live file wins (and
  /// is refreshed when the system says it went stale); otherwise the saved
  /// path is probed as is. Items that landed in a Trash do not exist here and
  /// are marked as such.
  public static func resolve(path: String, bookmark: Data?) -> Resolved {
    var wentToTrash = false
    if let bookmark, bookmark.count <= maxBookmarkBytes, let url = resolveURL(bookmark),
      FileManager.default.fileExists(atPath: url.path)
    {
      wentToTrash = FileReference.isInTrash(url)
      if !wentToTrash {
        return Resolved(url: url.standardizedFileURL, exists: true, bookmark: make(url) ?? bookmark)
      }
    }
    let url = URL(fileURLWithPath: path)
    let isThere = FileManager.default.fileExists(atPath: path)
    let exists = isThere && !FileReference.isInTrash(url)
    return Resolved(
      url: url, exists: exists, isInTrash: !exists && (isThere || wentToTrash), bookmark: bookmark)
  }

  private static func resolveURL(_ bookmark: Data) -> URL? {
    var isStale = false
    // `.withoutMounting`: an item on an unplugged share must not trigger a mount dialog.
    return try? URL(
      resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
      relativeTo: nil, bookmarkDataIsStale: &isStale)
  }
}
