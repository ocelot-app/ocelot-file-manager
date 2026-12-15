import Foundation

/// What the AppleScript model reads from disk when no pane has it loaded.
/// Apple Events want their answer before the handler returns, so these wait
/// on the main thread — each through `BoundedWait`, never longer than its
/// budget, and a listing is refused above `maxListedItems` (the exception to
/// "no file I/O on the main thread" that CLAUDE.md rule 5 names).
@MainActor
enum ScriptFileSystem {
  /// One stat: a local disk answers at once; a dead share must not hold a script longer.
  static let probeTimeout: Duration = .seconds(2)
  /// One folder listing, which a busy server may take a while to send.
  static let listingTimeout: Duration = .seconds(5)
  /// A folder with more entries is refused rather than listed in part.
  nonisolated static let maxListedItems = 10_000
  /// A loop over `items of folder …` asks for the listing once per item; a
  /// listing this fresh is reused instead of reading the folder again.
  static let listingReuse: Duration = .seconds(1)

  enum Failure: Error, Equatable {
    case tooManyItems(String)
  }

  /// The item at `url`, or nil when nothing is there.
  static func item(at url: URL) throws -> FileItem? {
    try BoundedWait.run(timeout: probeTimeout, path: url.path) {
      let keys = Set(DirectoryLoader.resourceKeys)
      guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
      return DirectoryLoader.item(url, values: values)
    }
  }

  /// The visible entries of a folder no pane shows, sorted by name.
  static func listing(of folder: URL, limit: Int = maxListedItems) throws -> [FileItem] {
    let now = ContinuousClock.now
    if let cached, cached.folder == folder, now - cached.time < listingReuse {
      return cached.items
    }
    let items = try BoundedWait.run(timeout: listingTimeout, path: folder.path) {
      try DirectoryLoader.loadSync(folder, includeHidden: false)
    }
    guard items.count <= limit else { throw Failure.tooManyItems(folder.path) }
    let sorted = items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    cached = (folder, sorted, now)
    return sorted
  }

  private static var cached: (folder: URL, items: [FileItem], time: ContinuousClock.Instant)?

  /// The mounted volumes the user sees, the startup disk first.
  static func volumes() throws -> [URL] {
    try BoundedWait.run(timeout: probeTimeout) { StandardLocations.mountedVolumes().map(\.url) }
  }

  /// The startup disk's name ("Macintosh HD"), read once: HFS paths start with it.
  static var startupDiskName: String {
    if let startupName { return startupName }
    let read = try? BoundedWait.run(timeout: probeTimeout) {
      try StandardLocations.root.resourceValues(forKeys: [.volumeNameKey]).volumeName
    }
    guard let read else { return fallbackDiskName }  // asked again next time
    startupName = read
    return read
  }

  /// What a disk is called when the system does not say: the name new Macs ship with.
  private static let fallbackDiskName = "Macintosh HD"
  private static var startupName: String?
}
