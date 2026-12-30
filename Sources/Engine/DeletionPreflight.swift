import Foundation

/// Permanent deletion removes a folder from the inside out. An entry that
/// may not be removed stops it there: everything removed before it is gone
/// for good, and the folder still stands, hollow, beside an error that says
/// it could not be deleted. So the whole selection is walked first, and one
/// such entry means that nothing is deleted at all.
enum DeletionPreflight {
  /// The first entry that may not be removed; `errorDescription` says why.
  struct Blocked: LocalizedError, Equatable {
    enum Reason: Equatable {
      /// A lock flag, on the entry or on the folder that holds it.
      case locked
      /// Permissions or an access-control entry, on the entry or its folder.
      case noPermission
      /// Refused with no lock on it: a folder macOS protects.
      case protected
      case readOnlyDisk
      /// Its contents could not be read; the system's own words.
      case unreadable(String)
    }

    let url: URL
    let reason: Reason

    var errorDescription: String? {
      let name = NameDirection.isolated(url.lastPathComponent)
      switch reason {
      case .locked: return String(localized: "“\(name)” is locked.")
      case .noPermission:
        return String(localized: "You don’t have permission to delete “\(name)”.")
      case .protected:
        return String(localized: "macOS does not allow “\(name)” to be deleted.")
      case .readOnlyDisk:
        return String(localized: "“\(name)” is on a read-only disk.")
      case .unreadable(let text): return text
      }
    }
  }

  /// Throws `Blocked` for the first entry of `urls`, or inside them, that
  /// the system would refuse to remove. Links are entries, never followed.
  /// A network volume is not walked: a server answers for its own rules
  /// only when the deletion is tried.
  static func check(_ urls: [URL]) throws {
    for url in urls where !MountTable.shared.isNetwork(url) {
      try check(url)
    }
  }

  private static func check(_ url: URL) throws {
    try checkEntry(url)
    var status = stat()
    guard lstat(url.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else { return }
    let names: [String]
    do {
      names = try FileManager.default.contentsOfDirectory(atPath: url.path)
    } catch {
      // Not listable: what is inside cannot be removed, so neither can it.
      throw Blocked(url: url, reason: Self.reason(unreadable: error))
    }
    for name in names {
      if Task.isCancelled { throw CancellationError() }
      try check(url.appendingPathComponent(name))
    }
  }

  /// The kernel's own answer for one entry: mode bits, lock flags and
  /// access-control entries of the entry and of its folder, in one call.
  private static func checkEntry(_ url: URL) throws {
    let code: Int32 = url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return EINVAL }
      return faccessat(AT_FDCWD, path, _DELETE_OK, AT_SYMLINK_NOFOLLOW) == 0 ? 0 : errno
    }
    switch code {
    case 0, ENOENT: return  // gone already: the deletion says so itself
    case EPERM: throw Blocked(url: url, reason: isLocked(url) ? .locked : .protected)
    case EACCES: throw Blocked(url: url, reason: .noPermission)
    case EROFS: throw Blocked(url: url, reason: .readOnlyDisk)
    default: return  // no verdict (a file system without the call): try as before
    }
  }

  /// The system answers "not permitted" for a lock and for its own
  /// protection alike: only the flags tell them apart.
  private static func isLocked(_ url: URL) -> Bool {
    let locks = UInt32(UF_IMMUTABLE | UF_APPEND) | UInt32(SF_IMMUTABLE | SF_APPEND)
    return [url, url.deletingLastPathComponent()].contains { entry in
      var status = stat()
      return lstat(entry.path, &status) == 0 && status.st_flags & locks != 0
    }
  }

  private static func reason(unreadable error: Error) -> Blocked.Reason {
    let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
    return underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(EACCES)
      ? .noPermission : .unreadable((error as NSError).localizedDescription)
  }
}
