import Foundation

/// Home's folders whose own attributes macOS guards. Reading even an
/// extended attribute of ~/Desktop, ~/Documents, ~/Downloads or the media
/// folders (a Finder tag, the custom-icon flag the system icon lookup
/// checks) asks the user for access before they opened any of them, and so
/// does touching a volume mounted inside a listed folder. A listing of Home
/// would raise a privacy question for each, so the listing reads no tags of
/// them and their icons come from their type, not from the folder.
public enum ProtectedFolders {
  /// A guarded folder's icon without reading it: the system type that
  /// carries the folder's picture, or the Bin (no such type; AppKit names its icon).
  public enum Icon: Equatable, Sendable {
    case type(String)
    case trash
  }

  /// Name in Home → its icon. The Bin is readable only with Full Disk Access.
  static let homeFolders: [String: Icon] = [
    "Desktop": .type("com.apple.desktop-folder"),
    "Documents": .type("com.apple.documents-folder"),
    "Downloads": .type("com.apple.downloads-folder"),
    "Music": .type("com.apple.music-folder"),
    "Movies": .type("com.apple.movie-folder"),
    ".Trash": .trash,
  ]

  /// The icon to show for `path` instead of asking the system about the
  /// folder itself, or nil for an ordinary path.
  public static func icon(for path: String, home: String) -> Icon? {
    let url = URL(fileURLWithPath: path)
    guard url.deletingLastPathComponent().standardizedFileURL.path == home else { return nil }
    return homeFolders[url.lastPathComponent]
  }

  /// Names of the network volumes mounted directly in `folder`, from the
  /// mount table (a stat of the mount point would already reach the volume).
  public static func networkMountNames(in folder: String, mountPoints: [String]) -> Set<String> {
    Set(
      mountPoints.compactMap { point in
        let url = URL(fileURLWithPath: point)
        return url.deletingLastPathComponent().standardizedFileURL.path == folder
          ? url.lastPathComponent : nil
      })
  }

  /// False for a guarded folder directly in `home`: its tags are not read.
  public static func readsTags(of name: String, in folder: String, home: String) -> Bool {
    !(folder == home && homeFolders[name] != nil)
  }
}
