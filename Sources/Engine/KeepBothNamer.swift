import Foundation

/// "Keep both" names: `name 2.ext`, `name 3.ext`, … (folders: `name 2`).
/// The single implementation reused by paste, conflicts and undo collisions.
public enum KeepBothNamer {
  /// - Parameters:
  ///   - source: the item whose name must be made unique inside `dir`.
  ///   - dir: destination directory.
  ///   - isDirectory: when true the whole name is the stem (no extension split).
  ///     Defaults to `source.hasDirectoryPath`; pass explicitly when known.
  ///   - existsCheck: injected so the namer stays pure and testable.
  public static func uniqueURL(
    for source: URL,
    in dir: URL,
    isDirectory: Bool? = nil,
    existsCheck: (URL) -> Bool
  ) -> URL {
    let name = source.lastPathComponent
    let treatAsDir = isDirectory ?? source.hasDirectoryPath
    let first = dir.appendingPathComponent(name)
    if !existsCheck(first) { return first }

    let (stem, ext) = split(name, isDirectory: treatAsDir)
    var counter = 2
    while true {
      let suffix = ext.isEmpty ? " \(counter)" : " \(counter).\(ext)"
      let url = dir.appendingPathComponent(fitted(stem, before: suffix) + suffix)
      if !existsCheck(url) { return url }
      counter += 1
    }
  }

  /// A name may hold at most this many bytes (UTF-8) on macOS volumes.
  public static let maxNameBytes = 255

  /// `stem`, shortened by whole characters until it and `suffix` fit in
  /// `maxNameBytes`: "name 2.ext" from a name already at the limit would
  /// otherwise be refused by the file system.
  static func fitted(_ stem: String, before suffix: String) -> String {
    let room = maxNameBytes - suffix.utf8.count
    guard stem.utf8.count > room else { return stem }
    var shortened = stem
    while shortened.utf8.count > room, !shortened.isEmpty { shortened.removeLast() }
    return shortened
  }

  /// Splits "archive.tar.gz" → ("archive.tar", "gz"); dot-files and folders keep the whole name.
  static func split(_ name: String, isDirectory: Bool) -> (stem: String, ext: String) {
    if isDirectory { return (name, "") }
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
    let ext = String(name[name.index(after: dot)...])
    if ext.isEmpty { return (name, "") }
    return (String(name[..<dot]), ext)
  }
}
