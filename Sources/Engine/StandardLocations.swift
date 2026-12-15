import Foundation

/// Well-known starting points. Lives in Engine so Features never touch FileManager.
public enum StandardLocations {
  public static var home: URL {
    FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
  }

  public static var desktop: URL? { userDirectory(.desktopDirectory) }
  public static var documents: URL? { userDirectory(.documentDirectory) }
  public static var downloads: URL? { userDirectory(.downloadsDirectory) }
  public static var root: URL { URL(fileURLWithPath: "/", isDirectory: true) }
  public static var applications: URL { URL(fileURLWithPath: "/Applications", isDirectory: true) }
  /// The user's Trash (`~/.Trash`). Hidden folder; navigable by path regardless of the hidden filter.
  public static var trash: URL { home.appendingPathComponent(".Trash", isDirectory: true) }

  public struct Volume: Hashable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public let isInternal: Bool
    public let isNetwork: Bool
    /// The startup disk: the only volume that can never be ejected.
    public let isRootFileSystem: Bool
    public internal(set) var totalCapacity: Int64?
    public internal(set) var availableCapacity: Int64?
    /// A network share's server address (`smb://me@Studio._smb._tcp.local/Public`).
    public var serverURL: URL? = nil
    public var id: String { url.path }
    /// Every volume but the startup disk can be ejected — USB and
    /// Thunderbolt disks (which macOS does not call "ejectable"), disk images,
    /// other partitions and network shares (where it means Disconnect).
    public var canEject: Bool { !isStartupDisk }
    /// The volume macOS runs from ("/" itself, should the flag be missing).
    public var isStartupDisk: Bool { isRootFileSystem || url.path == "/" }
    /// This volume with its capacity read again. A network volume keeps its
    /// numbers: asking a share whose server stopped answering blocks for
    /// minutes, and mounting or unmounting refreshes them anyway.
    public func withCurrentCapacity() -> Volume {
      guard !isNetwork else { return self }
      var copy = self
      copy.totalCapacity = FSAccess.totalCapacity(for: url)
      copy.availableCapacity = FSAccess.availableCapacity(for: url)
      return copy
    }

    /// This volume with `other`'s capacity numbers and nothing else of it.
    public func withCapacity(of other: Volume) -> Volume {
      var copy = self
      copy.totalCapacity = other.totalCapacity
      copy.availableCapacity = other.availableCapacity
      return copy
    }

    /// 0…1 used fraction for the capacity bar.
    public var usedFraction: Double? {
      guard let total = totalCapacity, total > 0, let free = availableCapacity else { return nil }
      return min(1, max(0, Double(total - free) / Double(total)))
    }
  }

  /// Mounted, visible volumes (the boot volume first), with capacity for the sidebar bars.
  /// Volumes another account mounted inside ITS home (container tools, FUSE, per-user
  /// network shares) are left out: they are private to that user and unreadable here.
  public static func mountedVolumes() -> [Volume] {
    let keys: [URLResourceKey] = [
      .volumeNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey,
      .volumeIsLocalKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
      .volumeURLForRemountingKey,
    ]
    let urls =
      FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
    let currentHome = home.path
    var volumes: [Volume] = []
    for url in urls {
      if isInsideAnotherUsersHome(url.standardizedFileURL.path, currentHome: currentHome) {
        continue
      }
      guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
      volumes.append(
        Volume(
          url: url.standardizedFileURL,
          name: values.volumeName ?? url.lastPathComponent,
          isInternal: values.volumeIsInternal ?? false,
          isNetwork: !(values.volumeIsLocal ?? true),
          isRootFileSystem: values.volumeIsRootFileSystem ?? false,
          totalCapacity: values.volumeTotalCapacity.map { Int64($0) },
          availableCapacity: values.volumeAvailableCapacityForImportantUsage,
          serverURL: values.volumeURLForRemounting))
    }
    return volumes.sorted { a, b in
      if a.url.path == "/" { return true }
      if b.url.path == "/" { return false }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }

  /// True for `/Users/<someone else>/…`. A pure path test on purpose: a stat on
  /// another user's dead network mount could block, and the answer is the same.
  public static func isInsideAnotherUsersHome(_ path: String, currentHome: String) -> Bool {
    let components = URL(fileURLWithPath: path).pathComponents  // ["/", "Users", "name", …]
    guard components.count >= 3, components[1] == "Users" else { return false }
    let owner = URL(fileURLWithPath: "/Users").appendingPathComponent(components[2]).path
    return !FSIdentity.path(currentHome, isInside: owner) && owner != "/Users/Shared"
  }

  public struct CloudLocation: Hashable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public var id: String { url.path }
  }

  /// iCloud Drive plus each provider folder under ~/Library/CloudStorage, when present.
  public static func cloudLocations() -> [CloudLocation] {
    var result: [CloudLocation] = []
    let icloud = CloudDrive.drive
    if FSAccess.isReadableDirectory(icloud) {
      result.append(CloudLocation(url: icloud, name: String(localized: "iCloud Drive")))
    }
    let storage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
    if let children = try? FileManager.default.contentsOfDirectory(
      at: storage, includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles])
    {
      for child in children
      where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        result.append(CloudLocation(url: child.standardizedFileURL, name: displayName(for: child)))
      }
    }
    return result
  }

  /// The system's display name ("Macintosh HD" for "/", localized folder names).
  /// On a network volume the folder's own name: the lookup would wait for the
  /// server, and callers (breadcrumbs, dialogs) run on the main actor.
  public static func displayName(for url: URL) -> String {
    if MountTable.shared.isNetwork(url) {
      return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
    }
    let name = FileManager.default.displayName(atPath: url.standardizedFileURL.path)
    return name.isEmpty ? url.lastPathComponent : name
  }

  private static func userDirectory(_ kind: FileManager.SearchPathDirectory) -> URL? {
    FileManager.default.urls(for: kind, in: .userDomainMask).first?.standardizedFileURL
  }

  /// Walks up from `url` until `exists` says yes; falls back to the root.
  /// Pure (the probe is injected) so it is unit-testable without a file system.
  public static func nearestExistingAncestor(of url: URL, exists: (URL) -> Bool) -> URL {
    var candidate = url.standardizedFileURL
    while !exists(candidate) {
      guard let parent = parent(of: candidate) else { return root }
      candidate = parent
    }
    return candidate
  }

  /// Parent directory, or nil at the volume root.
  public static func parent(of url: URL) -> URL? {
    if ArchiveURL.isArchiveURL(url) { return ArchiveURL.parent(of: url) }
    if RemoteURL.isRemote(url) { return RemoteURL.parent(of: url) }
    if PlaceURL.isPlaceURL(url) { return nil }
    // An app's folder in iCloud Drive sits inside iCloud Drive, not inside its container.
    if CloudDrive.container(ofAppFolder: url) != nil { return CloudDrive.drive }
    let standardized = url.standardizedFileURL
    guard standardized.path != "/" else { return nil }
    return standardized.deletingLastPathComponent().standardizedFileURL
  }
}
