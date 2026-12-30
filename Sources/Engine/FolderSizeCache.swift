import Foundation

/// Folder sizes in memory: what the panes read on the main actor. Keyed by
/// path; an entry counts only while the folder's own modification date is
/// the one it was measured under. Thread-safe; the disk side is
/// `FolderSizeStore` (SQLite), which refills this cache per listing.
public final class FolderSizeCache: @unchecked Sendable {
  public struct Entry: Equatable, Sendable {
    public var mtime: TimeInterval
    public var bytes: Int64
    public var files: Int
    public var folders: Int
    /// False when the walk stopped at its budget: `bytes` is a lower bound.
    public var complete: Bool
    /// The walk finished, but some folder below could not be read.
    public var hasUnreadable: Bool
    /// The number is the folder's size, not a lower bound of it.
    public var isExact: Bool { complete && !hasUnreadable }
    /// Something below changed since: the number is still shown, and the folder
    /// is measured again when it is on screen and its turn comes (rate-limited).
    public var stale: Bool

    public init(
      mtime: TimeInterval, bytes: Int64, files: Int, folders: Int, complete: Bool = true,
      hasUnreadable: Bool = false, stale: Bool = false
    ) {
      self.mtime = mtime
      self.bytes = bytes
      self.files = files
      self.folders = folders
      self.complete = complete
      self.hasUnreadable = hasUnreadable
      self.stale = stale
    }
  }

  /// Enough for the folders of many open listings; past it the least recently used tenth goes.
  public static let defaultCapacity = 20_000
  /// Modification dates are compared with this slack (stored as Double).
  static let mtimeTolerance: TimeInterval = 0.002

  public let capacity: Int

  private let lock = NSLock()
  // Guarded by `lock`. Invariant: `entries.count <= capacity`, and every key of
  // `entries` has a tick in `lastUsed`; the smallest ticks are evicted first.
  private var entries: [String: Entry] = [:]
  private var lastUsed: [String: UInt64] = [:]
  private var tick: UInt64 = 0

  public init(capacity: Int = FolderSizeCache.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  public var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return entries.count
  }

  /// The remembered size, or nil when the folder changed since (or was never measured).
  public func entry(for path: String, mtime: Date?) -> Entry? {
    lock.lock()
    defer { lock.unlock() }
    guard let entry = entries[path], Self.sameMtime(entry.mtime, Self.seconds(mtime)) else {
      return nil
    }
    touch(path)
    return entry
  }

  public func store(_ result: FolderSizer.Totals, for path: String, mtime: Date?) {
    store(
      Entry(
        mtime: Self.seconds(mtime), bytes: result.bytes, files: result.files,
        folders: result.folders,
        complete: result.complete, hasUnreadable: result.hasUnreadable), for: path)
  }

  public func store(_ entry: Entry, for path: String) {
    lock.lock()
    defer { lock.unlock() }
    entries[path] = entry
    touch(path)
    evictIfNeeded()
  }

  /// Marks `path` and every ancestor stale: a change inside a folder changes
  /// the size of everything above it, while a folder's own modification date
  /// only reflects its direct children. Numbers stay visible until replaced.
  /// Returns true when a remembered number turned stale (most changes on a
  /// busy disk touch nothing Ocelot has measured).
  @discardableResult
  public func markStale(_ path: String) -> Bool {
    markStale(affected: FolderSizeStore.selfAndAncestors(of: [path]))
  }

  /// The same for paths already widened to their ancestors.
  @discardableResult
  public func markStale(affected: Set<String>) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    var changed = false
    for path in affected where entries[path]?.stale == false {
      entries[path]?.stale = true
      changed = true
    }
    return changed
  }

  /// Marks everything at and below `path` stale (FSEvents could not say what changed in there).
  @discardableResult
  public func markSubtreeStale(_ path: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    var changed = false
    for key in entries.keys
    where (key == path || FSIdentity.path(key, isInside: path)) && entries[key]?.stale == false {
      entries[key]?.stale = true
      changed = true
    }
    return changed
  }

  /// Forgets everything (FSEvents history was lost: no number can be trusted).
  public func removeAll() {
    lock.lock()
    defer { lock.unlock() }
    entries.removeAll()
    lastUsed.removeAll()
  }

  /// A folder was deleted: it and everything below it go.
  public func removeSubtree(_ path: String) {
    lock.lock()
    defer { lock.unlock() }
    for key in entries.keys where key == path || FSIdentity.path(key, isInside: path) {
      entries[key] = nil
      lastUsed[key] = nil
    }
  }

  /// A folder was renamed or moved: same sizes, new paths.
  public func moveSubtree(from source: String, to destination: String) {
    lock.lock()
    defer { lock.unlock() }
    let moving = entries.filter { $0.key == source || FSIdentity.path($0.key, isInside: source) }
    for (key, entry) in moving {
      entries[key] = nil
      lastUsed[key] = nil
      let moved = destination + key.dropFirst(source.count)
      entries[moved] = entry
      touch(moved)
    }
  }

  // MARK: Internals (caller holds the lock)

  private func touch(_ path: String) {
    tick &+= 1
    lastUsed[path] = tick
  }

  private func evictIfNeeded() {
    guard entries.count > capacity else { return }
    let victims = lastUsed.sorted { $0.value < $1.value }.prefix(
      entries.count - capacity + capacity / 10)
    for (path, _) in victims {
      entries[path] = nil
      lastUsed[path] = nil
    }
  }

  static func seconds(_ date: Date?) -> TimeInterval { date?.timeIntervalSinceReferenceDate ?? 0 }

  static func sameMtime(_ a: TimeInterval, _ b: TimeInterval) -> Bool {
    abs(a - b) <= mtimeTolerance
  }
}
