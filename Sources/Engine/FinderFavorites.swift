import Foundation

/// Finder's sidebar Favorites ("Import from Finder…"). The list is a
/// keyed archive of items that carry bookmark data. The archive is read as a
/// plain property list and never unarchived: no class from the file is
/// instantiated, only the bookmark blobs are picked out and resolved.
public enum FinderFavorites {
  public enum ImportError: Error, Equatable {
    /// macOS keeps the list in a privacy-protected folder (Full Disk Access).
    case noAccess
    case notFound
    case malformed
  }

  /// The real list is a few kilobytes; anything far larger is not Finder's.
  public static let maxFileSize = 4 * 1_024 * 1_024
  /// More favorites than anyone keeps; a longer list is cut here.
  public static let maxItems = 500
  /// Every bookmark blob begins with this magic ("book").
  private static let bookmarkMagic = Data("book".utf8)

  /// The newest format first; older macOS versions wrote the earlier ones.
  public static var candidateFiles: [URL] {
    let folder = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(
        "Library/Application Support/com.apple.sharedfilelist", isDirectory: true)
    return ["sfl4", "sfl3", "sfl2"].map {
      folder.appendingPathComponent("com.apple.LSSharedFileList.FavoriteItems.\($0)")
    }
  }

  /// The local folders Finder's sidebar lists, in its order, each once.
  /// Files, packages, missing targets and non-local items (AirDrop, Recents,
  /// servers) are left out; nothing is mounted to resolve an item. Blocking.
  public static func folders(listFiles: [URL] = candidateFiles) throws -> [URL] {
    let data = try readFirst(of: listFiles)
    var seen = Set<String>()
    var folders: [URL] = []
    for bookmark in try bookmarks(inArchive: data) {
      guard let url = resolve(bookmark), seen.insert(url.path).inserted else { continue }
      folders.append(url)
    }
    return folders
  }

  /// The bookmark blobs of a keyed archive, in archive order.
  static func bookmarks(inArchive data: Data) throws -> [Data] {
    guard data.count <= maxFileSize,
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let objects = plist["$objects"] as? [Any]
    else { throw ImportError.malformed }
    let blobs = objects.compactMap { $0 as? Data }.filter { $0.starts(with: bookmarkMagic) }
    return Array(blobs.prefix(maxItems))
  }

  private static func readFirst(of files: [URL]) throws -> Data {
    for file in files {
      do {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxFileSize else { throw ImportError.malformed }
        return try Data(contentsOf: file)
      } catch let error as ImportError {
        throw error
      } catch {
        if isMissing(error) { continue }
        throw ImportError.noAccess
      }
    }
    throw ImportError.notFound
  }

  private static func isMissing(_ error: Error) -> Bool {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain {
      return ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError
    }
    return ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)
  }

  /// A folder on disk now, or nil.
  private static func resolve(_ bookmark: Data) -> URL? {
    var stale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
        relativeTo: nil, bookmarkDataIsStale: &stale),
      url.isFileURL,
      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
      values.isDirectory == true, values.isPackage != true
    else { return nil }
    return url.standardizedFileURL
  }
}
