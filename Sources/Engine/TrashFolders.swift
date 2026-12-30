import Foundation

/// The Trash folders themselves: the user's `~/.Trash`, a volume's `.Trashes`
/// and the per-user folders inside it. With hidden files shown they can be
/// selected like any folder; deleting, moving or renaming one would take
/// everything trashed with it, so file operations refuse them. Items inside
/// a Trash stay ordinary items.
public enum TrashFolders {
  /// True when `url` is a Trash folder. Compared by `lstat` identity, so a
  /// path that reaches the Trash through a linked folder is caught too, while
  /// a link that points at the Trash is only a link and may go.
  public static func contains(_ url: URL) -> Bool {
    guard url.isFileURL, let item = FSIdentity.Fingerprint.of(url) else { return false }
    if homeTrashes().contains(where: { $0.device == item.device && $0.inode == item.inode }) {
      return true
    }
    return isVolumeTrash(url)
  }

  /// True when `url` lies in a Trash: a deletion there is for good.
  static func holds(_ url: URL) -> Bool {
    var folder = url.deletingLastPathComponent()
    while folder.path != "/" {
      if folder.lastPathComponent.hasPrefix(".Trash"), contains(folder) { return true }
      folder = folder.deletingLastPathComponent()
    }
    return false
  }

  /// `~/.Trash`, and the folder file operations trash into instead (a test's).
  private static func homeTrashes() -> [FSIdentity.Fingerprint] {
    var folders = [StandardLocations.trash]
    switch FileOperations.trashLocation {
    case .system: break
    case .folder(let folder), .folderRefusing(let folder, _), .folderFull(let folder, _):
      folders.append(folder)
    }
    return folders.compactMap(FSIdentity.Fingerprint.of)
  }

  /// `<volume>/.Trashes` or one of its per-user folders.
  private static func isVolumeTrash(_ url: URL) -> Bool {
    let parent = url.deletingLastPathComponent()
    if url.lastPathComponent == trashesName { return isVolumeRoot(parent) }
    return parent.lastPathComponent == trashesName
      && isVolumeRoot(parent.deletingLastPathComponent())
  }

  private static let trashesName = ".Trashes"

  private static func isVolumeRoot(_ folder: URL) -> Bool {
    guard let volume = try? folder.resourceValues(forKeys: [.volumeURLKey]).volume else {
      return false
    }
    return FSIdentity.isSameFile(volume, folder)
  }

  /// Throws `trashFolder` for the first Trash folder among `urls`, before
  /// anything is changed.
  static func refuse(_ urls: [URL]) throws {
    if let trash = urls.first(where: contains) {
      throw FileOperationError.trashFolder(trash)
    }
  }
}
