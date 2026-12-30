import Foundation

/// Cheap access probes (no listing). Used for command availability.
public enum FSAccess {
  /// True when `url` is the mount point of a volume (its own `volumeURL`).
  public static func isVolumeRoot(_ url: URL) -> Bool {
    let standardized = url.standardizedFileURL
    guard let volume = (try? standardized.resourceValues(forKeys: [.volumeURLKey]))?.volume else {
      return false
    }
    return volume.standardizedFileURL.path == standardized.path
  }

  /// Total capacity of the volume holding `url`.
  public static func totalCapacity(for url: URL) -> Int64? {
    let values = try? uncached(url).resourceValues(forKeys: [.volumeTotalCapacityKey])
    return values?.volumeTotalCapacity.map { Int64($0) }
  }

  /// Free space the user can rely on (the capacity for important usage, the
  /// number the system reports as free) for the volume holding `url`.
  public static func availableCapacity(for url: URL) -> Int64? {
    let values = try? uncached(url).resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey
    ])
    return values?.volumeAvailableCapacityForImportantUsage
  }

  /// A URL object keeps the resource values it has answered, and off the main
  /// thread no run loop pass ever clears them: a long-lived URL would report
  /// the free space of the moment it was first asked. A fresh one asks the disk.
  static func uncached(_ url: URL) -> URL {
    guard url.isFileURL else { return url }
    return URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
  }

  /// Full Disk Access probe: TCC-protected locations are unreadable without it.
  /// Never cached across launches; callers re-probe when the app becomes active.
  public static func hasFullDiskAccess() -> Bool {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let probes = [
      home.appendingPathComponent("Library/Safari", isDirectory: true),
      home.appendingPathComponent("Library/Application Support/com.apple.TCC", isDirectory: true),
      home.appendingPathComponent("Library/Mail", isDirectory: true),
    ]
    for probe in probes where FileManager.default.fileExists(atPath: probe.path) {
      if (try? FileManager.default.contentsOfDirectory(atPath: probe.path)) != nil { return true }
    }
    return false
  }

  /// Existing, readable directory (follows symlinks). Used to validate typed paths.
  public static func isReadableDirectory(_ url: URL) -> Bool {
    isDirectory(url)
      && FileManager.default.isReadableFile(atPath: url.standardizedFileURL.path)
  }

  /// A folder, or a link to one, whether or not it may be read.
  public static func isDirectory(_ url: URL) -> Bool {
    var isDir: ObjCBool = false
    let path = url.standardizedFileURL.path
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
  }

  /// The folders a pane can be opened at. A package (an app, an .rtfd) is a
  /// file to the user, though a directory on disk; a link to a folder counts.
  public static func browsableFolders(among urls: [URL]) -> [URL] {
    urls.compactMap { url in
      // Another app may name a file by its number on the volume.
      let named = (url as NSURL).filePathURL ?? url
      guard isReadableDirectory(named) else { return nil }
      let target = uncached(named.resolvingSymlinksInPath())
      let isPackage = (try? target.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
      return isPackage ? nil : named
    }
  }

  /// Expands "~" and returns a standardized directory URL for user-typed text.
  public static func directoryURL(fromTyped text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let expanded = (trimmed as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
  }

  /// A typed path that is an existing regular FILE (tilde expanded); nil otherwise.
  public static func fileURL(fromTyped text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let expanded = (trimmed as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/") else { return nil }
    let url = URL(fileURLWithPath: expanded).standardizedFileURL
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
      values.isRegularFile == true
    else { return nil }
    return url
  }

  /// Everything PaneModel wants to know about a folder besides its listing,
  /// gathered in one place so it can run off the main actor (each probe is a
  /// syscall that blocks for as long as the volume's server takes to answer).
  public struct DirectoryStats: Sendable, Equatable {
    public var isWritable = false
    public var isVolumeRoot = false
    public var availableCapacity: Int64?
    public var totalCapacity: Int64?
    public init(isWritable: Bool = false) { self.isWritable = isWritable }
  }

  public static func directoryStats(_ url: URL) -> DirectoryStats {
    var stats = DirectoryStats()
    stats.isWritable = isWritableDirectory(url)
    stats.isVolumeRoot = isVolumeRoot(url)
    if stats.isVolumeRoot {
      stats.availableCapacity = availableCapacity(for: url)
      stats.totalCapacity = totalCapacity(for: url)
    }
    return stats
  }

  public static func isWritableDirectory(_ url: URL) -> Bool {
    var isDir: ObjCBool = false
    let path = url.standardizedFileURL.path
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue
    else { return false }
    return FileManager.default.isWritableFile(atPath: path)
  }
}
