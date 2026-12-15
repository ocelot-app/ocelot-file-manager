import Foundation

/// A column's `refreshWhenChanged` entry: a relative path such
/// as `.git/index`, looked up in the shown folder and then each ancestor —
/// the way git finds its repository. When the file's folder changes, the host
/// drops the column's cached values; the plugin is never woken for it.
public enum RefreshTrigger {
  /// A column watches a few files, not a tree.
  public static let maxPerColumn = 4
  public static let maxLength = 256
  /// Ancestors searched above the shown folder; deeper trees are not a repository layout.
  public static let maxAncestors = 32

  /// Relative, no `..`, no empty or `.` components, printable, bounded.
  public static func isValid(_ relative: String) -> Bool {
    guard !relative.isEmpty, relative.count <= maxLength, !relative.hasPrefix("/"),
      !relative.hasPrefix("~")
    else { return false }
    guard relative.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
      return false
    }
    let components = relative.split(separator: "/", omittingEmptySubsequences: false)
    return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  /// The first `<ancestor>/<relative>` that exists, from `folder` upwards.
  /// Blocking (stats): call off the main actor, never on a network volume.
  public static func resolve(_ relative: String, from folder: URL) -> URL? {
    guard isValid(relative) else { return nil }
    var cursor: URL? = folder.standardizedFileURL
    var steps = 0
    while let current = cursor, steps <= maxAncestors {
      let candidate = current.appendingPathComponent(relative)
      if FSIdentity.exists(candidate) { return candidate }
      guard current.path != "/" else { return nil }
      cursor = StandardLocations.parent(of: current)
      steps += 1
    }
    return nil
  }
}
