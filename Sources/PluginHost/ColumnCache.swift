import Foundation

/// Plugin column values keyed by `path|mtime|columnID`, with per-directory and
/// per-column indexes so one watcher event drops exactly that directory's entries
/// and disabling a plugin drops its columns. Least-recently-used entries are
/// evicted when the cache grows past `capacity`.
public actor ColumnCache {
  public static let defaultCapacity = 20_000

  private struct Entry {
    var value: ColumnValue
    let path: String
    let directory: String
    let column: String
    /// Monotonic use counter instead of a timestamp: cheap and never ties.
    var lastUse: UInt64
  }

  private var entries: [String: Entry] = [:]
  private var byDirectory: [String: Set<String>] = [:]
  private var byColumn: [String: Set<String>] = [:]
  /// column → path → keys (one per mtime seen): a plugin's invalidation of a
  /// few paths is a lookup, not a scan of every key of the column.
  private var byColumnPath: [String: [String: Set<String>]] = [:]
  private var useCounter: UInt64 = 0
  private let capacity: Int

  public init(capacity: Int = ColumnCache.defaultCapacity) { self.capacity = max(1, capacity) }

  public static func key(path: String, mtime: Date?, column: ColumnID) -> String {
    "\(path)|\(mtime?.timeIntervalSince1970 ?? 0)|\(column.rawValue)"
  }

  public var count: Int { entries.count }

  public func lookup(_ keys: [String]) -> [String: ColumnValue] {
    var hits: [String: ColumnValue] = [:]
    for key in keys {
      guard let entry = entries[key] else { continue }
      hits[key] = entry.value
      entries[key]?.lastUse = nextUse()
    }
    return hits
  }

  public func store(
    _ items: [(key: String, path: String, directory: String, column: ColumnID, value: ColumnValue)]
  ) {
    for item in items {
      entries[item.key] = Entry(
        value: item.value, path: item.path, directory: item.directory,
        column: item.column.rawValue, lastUse: nextUse())
      byDirectory[item.directory, default: []].insert(item.key)
      byColumn[item.column.rawValue, default: []].insert(item.key)
      byColumnPath[item.column.rawValue, default: [:]][item.path, default: []].insert(item.key)
    }
    evictIfOverCapacity()
  }

  /// One directory's entries (watcher event / explicit refresh).
  public func invalidate(directory: String) {
    for key in byDirectory[directory] ?? [] { remove(key) }
  }

  /// Everything a column ever produced (plugin disabled or reloaded).
  public func invalidate(column: ColumnID) {
    for key in byColumn[column.rawValue] ?? [] { remove(key) }
  }

  /// One column's entries for `paths` only (a plugin says its values changed
  /// although the files did not: `git add`, an index rebuilt).
  public func invalidate(column: ColumnID, paths: [String]) {
    for path in paths {
      for key in byColumnPath[column.rawValue]?[path] ?? [] { remove(key) }
    }
  }

  private func nextUse() -> UInt64 {
    useCounter += 1
    return useCounter
  }

  /// Sorting every entry once per overflow is cheaper than keeping an ordered
  /// list up to date on every lookup, and overflow is rare (capacity 20 000).
  private func evictIfOverCapacity() {
    guard entries.count > capacity else { return }
    let victims = entries.sorted { $0.value.lastUse < $1.value.lastUse }.prefix(
      entries.count - capacity)
    for (key, _) in victims { remove(key) }
  }

  private func remove(_ key: String) {
    guard let entry = entries.removeValue(forKey: key) else { return }
    byDirectory[entry.directory]?.remove(key)
    if byDirectory[entry.directory]?.isEmpty == true { byDirectory[entry.directory] = nil }
    byColumn[entry.column]?.remove(key)
    if byColumn[entry.column]?.isEmpty == true { byColumn[entry.column] = nil }
    byColumnPath[entry.column]?[entry.path]?.remove(key)
    if byColumnPath[entry.column]?[entry.path]?.isEmpty == true {
      byColumnPath[entry.column]?[entry.path] = nil
    }
    if byColumnPath[entry.column]?.isEmpty == true { byColumnPath[entry.column] = nil }
  }
}
