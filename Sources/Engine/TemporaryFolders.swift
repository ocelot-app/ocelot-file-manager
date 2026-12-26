import CommonCrypto
import Foundation

/// Ocelot's folders under the user's temporary directory (archive
/// extractions, server downloads): one per item, named by a hash, removed at
/// launch once nobody touched them for a day.
public enum TemporaryFolders {
  public static let root = FileManager.default.temporaryDirectory
    .appendingPathComponent(AppIdentity.systemName, isDirectory: true)
  /// Leftovers older than this are removed at launch: long enough for a file
  /// someone still has open, short enough that the folder does not grow.
  public static let maxAge: TimeInterval = 24 * 60 * 60
  /// Hashed before the key, so a folder name never equals a SHA-256 of the
  /// same text computed for another purpose (domain separation).
  static let hashDomain = "temporary-folder:"

  /// A short, stable folder name for `key`: the first half of its SHA-256 in hex.
  static func hashName(_ key: String) -> String {
    let bytes = Array((hashDomain + key).utf8)
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
    return Hex.lowercase(Array(digest.prefix(16)))
  }

  /// Removes the folders in `root` nobody touched for `age`.
  static func purge(_ root: URL, olderThan age: TimeInterval, now: Date) {
    for folder in untouched(in: root, olderThan: age, now: now) {
      try? FileManager.default.removeItem(at: folder)
    }
  }

  /// The items right inside `root` nobody touched for `age`. A folder's own
  /// date changes only when an entry right inside it comes or goes, so an
  /// old one is walked: a file saved deep inside it, or an edit kept there
  /// an hour ago, keeps the whole folder off the list.
  static func untouched(in root: URL, olderThan age: TimeInterval, now: Date) -> [URL] {
    guard
      let items = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles])
    else { return [] }
    let cutoff = now.addingTimeInterval(-age)
    return items.filter { !touched($0, since: cutoff) }
  }

  /// True when the item or anything inside it changed after `cutoff`; the
  /// walk stops at the first such entry and never follows links.
  static func touched(_ item: URL, since cutoff: Date) -> Bool {
    if modified(item) > cutoff { return true }
    guard
      let walk = FileManager.default.enumerator(
        at: item, includingPropertiesForKeys: [.contentModificationDateKey])
    else { return false }
    for case let entry as URL in walk where modified(entry) > cutoff { return true }
    return false
  }

  private static func modified(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
      .contentModificationDate ?? .distantPast
  }
}
