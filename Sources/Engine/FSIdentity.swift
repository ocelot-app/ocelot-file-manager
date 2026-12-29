import Foundation

/// File identity helpers. Never compare paths as strings to decide "same file":
/// APFS is case-insensitive by default and names may differ in Unicode normalization.
public enum FSIdentity {
  /// True when both URLs resolve to the same file-system object
  /// (same volume + inode via `fileResourceIdentifier`). Missing files → false.
  public static func isSameFile(_ a: URL, _ b: URL) -> Bool {
    guard let ia = identifier(of: a), let ib = identifier(of: b) else { return false }
    return ia.isEqual(ib)
  }

  /// The move-into-self data-loss guard: true when `candidate` is `ancestor`
  /// itself or lies anywhere inside it.
  ///
  /// Symlinks in the candidate path are resolved first (`/a/link/sub` with
  /// `link → /b` IS inside `/b`); the ancestor keeps its own last component so
  /// that moving a symlink itself is not mistaken for moving its target. The
  /// prefix is then confirmed by identity, so case and normalization
  /// differences cannot fool the check.
  public static func isDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
    let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
    let candidateComponents = resolved.pathComponents
    let ancestorComponents = resolvingSymlinksAboveLeaf(ancestor).pathComponents

    if candidateComponents.count < ancestorComponents.count { return false }
    if candidateComponents.count == ancestorComponents.count {
      // The place the link leads to: a link's own identity is never the folder's.
      return isSameFile(resolved, ancestor)
    }

    let prefix = Array(candidateComponents.prefix(ancestorComponents.count))
    if prefix == ancestorComponents { return true }
    let prefixURL = URL(fileURLWithPath: NSString.path(withComponents: prefix), isDirectory: true)
    return isSameFile(prefixURL, ancestor)
  }

  /// True when `item` lies inside `folder`, so that trashing the folder takes
  /// the item with it. A symbolic link counts by where it lies, not by where
  /// it leads: `isDescendant` follows the link and would look elsewhere.
  public static func holds(_ folder: URL, _ item: URL) -> Bool {
    let parent = item.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
    return isDescendant(parent, of: folder)
  }

  /// Resolves symlinks in every component except the last one.
  private static func resolvingSymlinksAboveLeaf(_ url: URL) -> URL {
    let standardized = url.standardizedFileURL
    let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
    return parent.appendingPathComponent(standardized.lastPathComponent)
  }

  /// Same volume ⇒ moving `item` into `folder` is an atomic rename; otherwise
  /// a move is copy + delete. The item counts as itself (a link moves as a
  /// link), the folder by where its entries land: a folder reached through
  /// a link to another disk is on that disk, not on the link's.
  public static func sameVolume(_ item: URL, _ folder: URL) -> Bool {
    let landing = isSymbolicLink(folder) ? folder.resolvingSymlinksInPath() : folder
    guard let va = volumeIdentifier(of: item), let vb = volumeIdentifier(of: landing) else {
      return false
    }
    return va.isEqual(vb)
  }

  private static func isSymbolicLink(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
  }

  /// `fileExists` follows symlinks, so a dangling link reports "missing" even
  /// though its name is taken; `checkResourceIsReachable` sees the link itself.
  /// Both are needed to decide whether a destination name is free.
  public static func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
      || (try? url.checkResourceIsReachable()) == true
  }

  /// The entry is known to be gone. Any other failure — no permission, a
  /// server that does not answer — says nothing about it.
  public static func isGone(_ url: URL) -> Bool {
    var status = stat()
    guard lstat(url.path, &status) != 0 else { return false }
    return errno == ENOENT || errno == ENOTDIR
  }

  /// The items of a list that lie inside no other item of it, each once: an
  /// operation on a folder covers everything below it, and a second pass over
  /// a child (or over the same item named twice) would only find it gone.
  public static func outermost(_ urls: [URL]) -> [URL] {
    // Each path's ancestors are looked up in a set: a Select All of 30 000
    // items costs 30 000 × depth lookups, not 30 000² comparisons.
    let paths = urls.map(listedPath)
    let listed = Set(paths)
    var kept = Set<String>()
    return urls.indices.filter { index in
      let path = paths[index]
      guard kept.insert(path).inserted else { return false }  // named twice: the first stays
      return !ancestors(of: path).contains(where: listed.contains)
    }.map { urls[$0] }
  }

  /// The folders macOS keeps under "/private" and also shows at the top level.
  private static let privateFolders = ["/private/tmp", "/private/var", "/private/etc"]

  /// A path that spells two items of one list the same way.
  /// `standardizedFileURL` drops "/private" only while the item can be
  /// reached, so a broken link would be spelled unlike the folder it lies in.
  static func listedPath(_ url: URL) -> String {
    let standardized = url.standardizedFileURL.path
    guard privateFolders.contains(where: { path(standardized, isInside: $0) }) else {
      return standardized
    }
    return String(standardized.dropFirst("/private".count))
  }

  /// "/a/b/c" → "/a/b", "/a", "/".
  static func ancestors(of path: String) -> [String] {
    var result: [String] = []
    var current = path
    while current != "/", let slash = current.lastIndex(of: "/") {
      current = slash == current.startIndex ? "/" : String(current[..<slash])
      result.append(current)
    }
    return result
  }

  /// Component-wise containment of plain paths (no file-system access):
  /// `/Volumes/share` contains `/Volumes/share/a` and itself, never `/Volumes/shared`.
  public static func path(_ path: String, isInside directory: String) -> Bool {
    if path == directory || directory == "/" { return true }
    return path.hasPrefix(directory + "/")
  }

  /// `path` after the item at `old` moved to `new`: nil for a path that is
  /// neither that item nor inside it.
  public static func path(_ path: String, movedFrom old: String, to new: String) -> String? {
    guard old != "/", FSIdentity.path(path, isInside: old) else { return nil }
    return new + path.dropFirst(old.count)
  }

  public static func volumeIdentifier(of url: URL) -> (
    NSCopying & NSSecureCoding & NSObjectProtocol
  )? {
    (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
  }

  public static func identifier(of url: URL) -> (NSCopying & NSSecureCoding & NSObjectProtocol)? {
    (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
  }

  /// A folder as the volume knows it, whatever path leads to it now. A path
  /// names a place; this names the folder that was at that place.
  public struct FolderIdentity: Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64

    /// A link to a folder is followed: what is entered there is the folder.
    public static func of(_ url: URL) -> FolderIdentity? {
      var status = stat()
      let found = url.withUnsafeFileSystemRepresentation { path in
        path.map { stat($0, &status) == 0 } ?? false
      }
      guard found, (status.st_mode & S_IFMT) == S_IFDIR else { return nil }
      return FolderIdentity(
        device: Fingerprint.deviceNumber(status.st_dev), inode: UInt64(status.st_ino))
    }

    /// True while the folder at `url` is this one.
    public func isStill(at url: URL) -> Bool { FolderIdentity.of(url) == self }
  }

  /// What a plan remembers about an item it may destroy later: the entry
  /// itself (`lstat`, so a link is the link), its size and modification
  /// time, and the folder that holds it. Checked again before the item is
  /// trashed, because minutes pass between the scan and the run while the
  /// user reads the conflict sheet.
  ///
  /// The folder is part of it because one file can have several names (hard
  /// links): put another folder at the path, with a link to the same file
  /// under the same name, and the entry alone still matches. The decision
  /// was made about the item in the folder the user saw.
  public struct Fingerprint: Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let size: Int64
    public let modified: Date?
    public let isDirectory: Bool
    /// The folder holding the entry; nil when it could not be read.
    public let holder: FolderIdentity?

    public init(
      device: UInt64, inode: UInt64, size: Int64, modified: Date?, isDirectory: Bool,
      holder: FolderIdentity? = nil
    ) {
      self.device = device
      self.inode = inode
      self.size = size
      self.modified = modified
      self.isDirectory = isDirectory
      self.holder = holder
    }

    public static func of(_ url: URL) -> Fingerprint? {
      var status = stat()
      let found = url.withUnsafeFileSystemRepresentation { path in
        path.map { lstat($0, &status) == 0 } ?? false
      }
      guard found else { return nil }
      let seconds = TimeInterval(status.st_mtimespec.tv_sec)
      let nanoseconds = TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000
      return Fingerprint(
        device: deviceNumber(status.st_dev), inode: UInt64(status.st_ino),
        size: Int64(status.st_size),
        modified: Date(timeIntervalSince1970: seconds + nanoseconds),
        isDirectory: (status.st_mode & S_IFMT) == S_IFDIR,
        holder: FolderIdentity.of(url.deletingLastPathComponent()))
    }

    /// `dev_t` is signed and may be negative (NODEV is -1): its bits, never a trap.
    static func deviceNumber(_ device: dev_t) -> UInt64 {
      UInt64(UInt32(bitPattern: device))
    }

    /// The same entry (device and inode) in the same folder, whatever it
    /// holds now. Both fingerprints are of one path, read at two moments.
    public func isSameEntry(as current: Fingerprint) -> Bool {
      device == current.device && inode == current.inode && isDirectory == current.isDirectory
        && holder == current.holder
    }

    /// The same entry, and for a file the same bytes as far as size and time
    /// tell. A folder matches by identity alone: its children may change
    /// without making it another folder.
    public func matches(_ current: Fingerprint) -> Bool {
      guard isSameEntry(as: current) else { return false }
      return isDirectory || (size == current.size && modified == current.modified)
    }

    /// True when the entry at `url` is still the one fingerprinted, unchanged.
    public func stillMatches(_ url: URL) -> Bool {
      Fingerprint.of(url).map(matches) ?? false
    }

    /// True when the entry at `url` is still the one fingerprinted, edited or not.
    public func stillSameEntry(at url: URL) -> Bool {
      Fingerprint.of(url).map(isSameEntry) ?? false
    }
  }
}
