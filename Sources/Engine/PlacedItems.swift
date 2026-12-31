import Foundation

/// What the merges of one run put in place. Two arriving items can want one
/// name: "A.txt" and "a.txt" from a volume that tells case apart, or the
/// same name out of two folders merged into one. "Replace" speaks of what
/// was there before, so the second one must not take the first one's place.
struct PlacedItems {
  /// The path alone does not do: where case counts, "a.txt" that was there
  /// before is not the "A.txt" that arrived. Nor does the entry's number:
  /// some volumes give all their empty files the same one.
  private struct Key: Hashable {
    let path: String
    let device: dev_t
    let inode: ino_t

    init?(_ url: URL) {
      var status = stat()
      guard lstat(url.path, &status) == 0 else { return nil }
      path = FileNameKey.key(url.path, caseSensitive: false)
      device = status.st_dev
      inode = status.st_ino
    }
  }

  private var keys: Set<Key> = []

  mutating func insert(_ url: URL) {
    if let key = Key(url) { keys.insert(key) }
  }

  func contains(_ url: URL) -> Bool { Key(url).map(keys.contains) ?? false }
}
