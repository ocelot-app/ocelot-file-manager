import Foundation

/// Snapshot of the mount table: which mount points are network file systems,
/// and of which kind. Built from `mountedVolumeURLs` (the kernel's cached
/// mount list — no round trip to any server), so it is safe to consult from
/// any thread, including the main actor, even while a share is hanging.
public struct MountTable: Sendable, Equatable {
  /// One network mount: its standardized mount point and the file system's
  /// type name as the kernel reports it (`smbfs`, `nfs`, `webdav`, `afpfs`…).
  public struct Mount: Sendable, Equatable {
    public let path: String
    public let fileSystemType: String
    public init(path: String, fileSystemType: String) {
      self.path = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
      self.fileSystemType = fileSystemType.lowercased()
    }
  }

  /// Network mounts, longest mount point first: the deepest mount wins.
  public let networkMounts: [Mount]

  /// Standardized mount-point paths of network volumes (SMB, AFP, NFS, WebDAV…).
  public var networkMountPoints: [String] { networkMounts.map(\.path) }

  public init(networkMounts: [Mount]) {
    self.networkMounts = networkMounts.sorted { $0.path.count > $1.path.count }
  }

  /// Mounts whose type does not matter (tests of the prefix rule).
  public init(networkMountPoints: [String]) {
    self.init(networkMounts: networkMountPoints.map { Mount(path: $0, fileSystemType: "") })
  }

  /// Reads the live mount table. `volumeIsLocal == false` marks a network volume.
  public static func current() -> MountTable {
    let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeTypeNameKey]
    let urls =
      FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []
    var network: [Mount] = []
    for url in urls {
      // Values were prefetched by mountedVolumeURLs; this reads the URL's cache.
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsLocal == false
      else { continue }
      network.append(
        Mount(path: url.standardizedFileURL.path, fileSystemType: values.volumeTypeName ?? ""))
    }
    return MountTable(networkMounts: network)
  }

  /// True when `url` lives on a network volume: longest mount point that is a
  /// component-wise prefix of the path (`/Volumes/share` matches
  /// `/Volumes/share/a`, never `/Volumes/shared`).
  public func isNetwork(_ url: URL) -> Bool {
    networkMountPoint(for: url) != nil
  }

  /// Mount point of the network volume holding `url`, or nil for local paths.
  public func networkMountPoint(for url: URL) -> String? {
    networkMount(for: url)?.path
  }

  /// The network mount holding `url` (by its own path, links not followed).
  public func networkMount(for url: URL) -> Mount? {
    let path = url.standardizedFileURL.path
    return networkMounts.first { FSIdentity.path(path, isInside: $0.path) }
  }

  // MARK: Process-wide cache

  /// Shared snapshot, refreshed on demand after `maxAge` or explicitly on
  /// mount/unmount notifications. Lock-protected: read from any thread.
  public static let shared = Cache()

  public final class Cache: @unchecked Sendable {
    // @unchecked: `table` and `stamp` are only touched under `lock`; `maxAge` is immutable.
    private let lock = NSLock()
    private var table: MountTable?
    private var stamp = Date.distantPast
    /// Mount changes without a notification (CLI `mount`) are picked up within this window.
    public let maxAge: TimeInterval

    init(maxAge: TimeInterval = 2.0) { self.maxAge = maxAge }

    public var snapshot: MountTable {
      if let cached = cachedIfFresh() { return cached }
      // Read the mount table outside the lock: readers are not serialised behind it.
      let fresh = MountTable.current()
      store(fresh)
      return fresh
    }

    private func cachedIfFresh() -> MountTable? {
      lock.lock()
      defer { lock.unlock() }
      guard let table, Date().timeIntervalSince(stamp) < maxAge else { return nil }
      return table
    }

    private func store(_ fresh: MountTable) {
      lock.lock()
      table = fresh
      stamp = Date()
      lock.unlock()
    }

    public func refresh() {
      store(MountTable.current())
    }

    public func isNetwork(_ url: URL) -> Bool { snapshot.isNetwork(url) }
    public func networkMountPoint(for url: URL) -> String? { snapshot.networkMountPoint(for: url) }
    public func networkMount(for url: URL) -> Mount? { snapshot.networkMount(for: url) }
    public var networkMountPoints: [String] { snapshot.networkMountPoints }
  }
}
