import Foundation

/// An archive entry may come out larger than its listing says: a zip
/// written without ZIP64 keeps only the low 32 bits of a size, so a 5 GB
/// file is listed as 1 GB and has to be let grow, and a hostile archive uses
/// the same allowance to write far more than it lists. Growth past the
/// listed size is watched on the startup disk only: filled to the last byte
/// it stops every other app from saving, while any other disk simply
/// reports itself full and the extraction is removed.
public struct StartupDiskReserve: Sendable {
  /// Kept free on the startup disk: room for other apps to go on saving
  /// while a stopped extraction removes what it wrote.
  public static let defaultBytes: Int64 = 1 << 30
  /// How much may be written between two checks: a quarter of the reserve,
  /// so one stretch of writing cannot use it all up.
  public static let defaultCheckInterval: Int64 = 256 << 20

  public var bytes: Int64
  public var checkInterval: Int64
  /// Free bytes on the volume holding a path; nil when it does not say.
  public var free: @Sendable (URL) -> Int64?
  public var isOnStartupDisk: @Sendable (URL) -> Bool

  public init(
    bytes: Int64 = defaultBytes, checkInterval: Int64 = defaultCheckInterval,
    free: @escaping @Sendable (URL) -> Int64?,
    isOnStartupDisk: @escaping @Sendable (URL) -> Bool
  ) {
    self.bytes = bytes
    self.checkInterval = checkInterval
    self.free = free
    self.isOnStartupDisk = isOnStartupDisk
  }

  public static let system = StartupDiskReserve(
    free: { freeBytes(at: $0) }, isOnStartupDisk: { onStartupDisk($0) })

  /// Whether a write at `url` may grow further: anywhere but the startup
  /// disk, and there while more than the reserve is free.
  public func allowsGrowth(at url: URL) -> Bool {
    guard isOnStartupDisk(url), let free = free(url) else { return true }
    return free > bytes
  }

  /// For a tool that writes on its own, where only the disk shows how much
  /// it wrote: true once the free space has dropped by more than the
  /// listing declared and the reserve is reached.
  public func stopsTool(declared: Int64, freeBefore: Int64?, at url: URL) -> Bool {
    guard let freeBefore, let now = free(url), freeBefore - now > declared else { return false }
    return !allowsGrowth(at: url)
  }

  /// The plain free space (`statfs`), without the purgeable space the
  /// system could make: it answers in microseconds, so a write can ask it
  /// as it goes, and it is the smaller, safer figure.
  static func freeBytes(at url: URL) -> Int64? {
    var info = statfs()
    guard statfs(existingAncestor(of: url).path, &info) == 0 else { return nil }
    let (total, overflow) = Int64(clamping: info.f_bavail).multipliedReportingOverflow(
      by: Int64(info.f_bsize))
    return overflow ? .max : total
  }

  /// The startup disk is the one holding the home folder: on APFS the
  /// system and the user's data are two volumes sharing its space, and the
  /// home folder is on the data volume, as is the temporary folder.
  static func onStartupDisk(_ url: URL) -> Bool {
    guard let device = deviceID(of: url),
      let home = deviceID(of: FileManager.default.homeDirectoryForCurrentUser)
    else { return false }
    return device == home
  }

  private static func deviceID(of url: URL) -> dev_t? {
    var info = stat()
    guard stat(existingAncestor(of: url).path, &info) == 0 else { return nil }
    return info.st_dev
  }

  /// A file about to be written may not exist yet; its volume is its folder's.
  private static func existingAncestor(of url: URL) -> URL {
    var current = url
    while !FileManager.default.fileExists(atPath: current.path), current.pathComponents.count > 1 {
      current.deleteLastPathComponent()
    }
    return current
  }
}
