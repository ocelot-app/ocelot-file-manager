import Foundation

/// Where `FileOperations.trash` puts items. The system Trash is shared by every
/// process of the user, so a test harness swaps in a folder of its own and
/// nothing a test trashes can outlive the test.
public enum TrashLocation: Sendable {
  /// `FileManager.trashItem`: the volume's Trash, the system's.
  case system
  /// Items move into this folder under keep-both names.
  case folder(URL)
  /// The same, but the items at `refused` paths are refused as on a volume
  /// without a Trash: how tests reach that path without such a volume.
  case folderRefusing(URL, refused: Set<String>)
}

extension FileOperations {
  /// Process-wide: a harness sets it once before any operation runs, production
  /// never touches it. Lock-protected because operations run on background tasks.
  public static var trashLocation: TrashLocation {
    get {
      trashLocationLock.lock()
      defer { trashLocationLock.unlock() }
      return currentTrashLocation
    }
    set {
      trashLocationLock.lock()
      currentTrashLocation = newValue
      trashLocationLock.unlock()
    }
  }
  /// False when `url` is known to have no Trash to go to. Only a hint that
  /// spares a copy made for nothing: a wrong "true" is found out when the
  /// item is trashed, and nothing is ever deleted on this answer alone.
  static func hasTrash(for url: URL) -> Bool {
    switch trashLocation {
    case .folder:
      return true
    case .folderRefusing(_, let refused):
      return !refused.contains(url.path)
    case .system:
      do {
        _ = try FileManager.default.url(
          for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
        return true
      } catch {
        return !isNoTrashError(error)
      }
    }
  }

  private static let trashLocationLock = NSLock()
  // Guarded by `trashLocationLock`.
  nonisolated(unsafe) private static var currentTrashLocation = TrashLocation.system
}
