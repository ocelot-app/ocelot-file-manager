import Foundation

/// Why there is nothing to work with at a path. "Changed", "deleted" and
/// "its disk is not connected" need different answers from the user, and a
/// failed look alone tells none of them.
public enum ItemAbsence: Equatable, Sendable {
  case gone
  /// On a volume that is not mounted now: the item is back with its disk.
  case diskAway
  /// There may be an item, but the system does not let it be looked at.
  case unreadable(code: Int32)

  /// Nil when there is an entry at `url` (a link counts, whatever it leads to).
  public static func of(_ url: URL) -> ItemAbsence? {
    var status = stat()
    let code: Int32 = url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return EINVAL }
      return lstat(path, &status) == 0 ? 0 : errno
    }
    if code == 0 { return nil }
    if UndoStack.isAway(url) { return .diskAway }
    return code == ENOENT || code == ENOTDIR ? .gone : .unreadable(code: code)
  }

  /// Said beside the item's name.
  public var reason: String {
    switch self {
    case .gone: return String(localized: "The item no longer exists.")
    case .diskAway: return String(localized: "The disk it is on is not connected.")
    case .unreadable(let code):
      return NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
    }
  }

  /// Said of a destination folder, beside the name of an item that was to go there.
  public var destinationReason: String {
    switch self {
    case .gone: return String(localized: "The destination folder no longer exists.")
    case .diskAway: return String(localized: "The disk of the destination folder is not connected.")
    case .unreadable: return reason
    }
  }
}
