import Foundation
import UniformTypeIdentifiers

/// What a symbolic link or a Finder alias in a listing points to.
/// Plain data, filled by `LinkResolver` while listing.
public struct LinkInfo: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case symlink
    /// A Finder alias file: a bookmark that follows its target through renames and moves.
    case alias
  }

  public enum Target: Hashable, Sendable {
    case folder
    case package
    case file
    /// Broken: the target does not exist.
    case missing
    /// Its volume is not mounted: the original may be there, on its disk.
    case notConnected
    /// Broken: the chain of links never ends (`a → b → a`).
    case cycle
    /// A folder on the way cannot be searched (permissions).
    case unreachable
    /// On a network volume: deliberately not touched while listing; probed with a timeout on open.
    case remote
  }

  public let kind: Kind
  /// What the link says: the `readlink` text (may be relative) or the alias's stored path.
  public let rawTarget: String
  /// Absolute target as the user would type it (relative symlink targets joined to the
  /// link's folder, not physically resolved). Nil when the alias stores no path.
  public let targetURL: URL?
  public let target: Target
  /// The target is the link's own folder or one of its ancestors: entering it is
  /// harmless, but the sidebar tree must not offer it as an expandable branch.
  public let pointsToAncestor: Bool
  /// Type and size of the target, so Kind and Size describe what the user gets.
  public let targetContentType: String?
  public let targetSize: Int64?

  public init(
    kind: Kind, rawTarget: String, targetURL: URL?, target: Target, pointsToAncestor: Bool = false,
    targetContentType: String? = nil, targetSize: Int64? = nil
  ) {
    self.kind = kind
    self.rawTarget = rawTarget
    self.targetURL = targetURL
    self.target = target
    self.pointsToAncestor = pointsToAncestor
    self.targetContentType = targetContentType
    self.targetSize = targetSize
  }

  /// Leads nowhere now.
  public var isBroken: Bool { target == .missing || target == .cycle || target == .notConnected }
}

/// Reads links found in a listing. Every disk access goes through
/// `PathResolver`, so a link into a network volume is reported as `.remote`
/// instead of being followed.
public enum LinkResolver {
  /// An alias file is a few kilobytes of bookmark data; anything bigger is not one.
  static let maxAliasFileBytes = 1_024 * 1_024

  public static func resolveSymlink(at link: URL, mounts: MountTable = MountTable.shared.snapshot)
    -> LinkInfo
  {
    guard let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else {
      return LinkInfo(kind: .symlink, rawTarget: "", targetURL: nil, target: .missing)
    }
    let folder = link.deletingLastPathComponent()
    let joined = raw.hasPrefix("/") ? raw : folder.path + "/" + raw
    let shown = URL(fileURLWithPath: joined).standardizedFileURL
    return describe(
      kind: .symlink, raw: raw, shown: shown, physicalInput: joined, linkFolder: folder,
      mounts: mounts)
  }

  /// Reads the path stored in the alias without resolving it (resolution may
  /// mount volumes or wait for servers); `PaneModel` resolves fully on open.
  public static func readAlias(
    at alias: URL, fileSize: Int?, mounts: MountTable = MountTable.shared.snapshot
  ) -> LinkInfo {
    guard (fileSize ?? 0) <= maxAliasFileBytes,
      let data = try? URL.bookmarkData(withContentsOf: alias),
      let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path,
      path.hasPrefix("/")
    else {
      return LinkInfo(kind: .alias, rawTarget: "", targetURL: nil, target: .missing)
    }
    let shown = URL(fileURLWithPath: path).standardizedFileURL
    return describe(
      kind: .alias, raw: path, shown: shown, physicalInput: path,
      linkFolder: alias.deletingLastPathComponent(), mounts: mounts)
  }

  private static func describe(
    kind: LinkInfo.Kind, raw: String, shown: URL, physicalInput: String,
    linkFolder: URL, mounts: MountTable
  ) -> LinkInfo {
    let resolution = PathResolver.resolve(physicalInput, mounts: mounts)
    if resolution.reachesNetwork {
      return LinkInfo(kind: kind, rawTarget: raw, targetURL: shown, target: .remote)
    }
    if let failure = resolution.failure {
      let target: LinkInfo.Target
      switch failure {
      case .cycle: target = .cycle
      case .missing:
        let isAway = UndoStack.isAway(URL(fileURLWithPath: resolution.path))
        target = isAway ? .notConnected : .missing
      case .unreachable: target = .unreachable
      }
      return LinkInfo(kind: kind, rawTarget: raw, targetURL: shown, target: target)
    }
    let physical = URL(fileURLWithPath: resolution.path)
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentTypeKey, .fileSizeKey]
    guard let values = try? physical.resourceValues(forKeys: keys) else {
      return LinkInfo(kind: kind, rawTarget: raw, targetURL: shown, target: .missing)
    }
    let isFolder = values.isDirectory ?? false
    let target: LinkInfo.Target =
      isFolder ? ((values.isPackage ?? false) ? .package : .folder) : .file
    let loops = target == .folder && isAncestor(physical, ofFolder: linkFolder, mounts: mounts)
    return LinkInfo(
      kind: kind, rawTarget: raw, targetURL: shown, target: target, pointsToAncestor: loops,
      targetContentType: values.contentType?.identifier,
      targetSize: isFolder ? nil : values.fileSize.map { Int64($0) })
  }

  /// True when `target` (physical) is `folder` itself or one of its ancestors.
  /// Paths first (cheap), then file identity for each ancestor, because a
  /// link's text may differ from the disk in case or Unicode normalization.
  static func isAncestor(_ target: URL, ofFolder folder: URL, mounts: MountTable) -> Bool {
    let folderPath = PathResolver.resolve(folder.standardizedFileURL.path, mounts: mounts).path
    if FSIdentity.path(folderPath, isInside: target.path) { return true }
    var cursor = URL(fileURLWithPath: folderPath)
    while true {
      if FSIdentity.isSameFile(cursor, target) { return true }
      let parent = cursor.deletingLastPathComponent()
      if parent.path == cursor.path { return false }
      cursor = parent
    }
  }
}
