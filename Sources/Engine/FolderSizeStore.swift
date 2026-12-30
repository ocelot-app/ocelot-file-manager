import Foundation

/// Folder sizes on disk: one table in the
/// cache database (`~/Library/Caches/<bundle id>/Cache.sqlite`). Rows are
/// read per listing (`parent = folder`), written in batches, invalidated by
/// path, moved with renames, evicted by last use. Everything here can be
/// computed again, so a damaged file or an unknown schema simply starts over.
public actor FolderSizeStore {
  public struct Row: Equatable, Sendable {
    public var path: String
    public var parent: String
    /// UUID of the volume the folder was measured on: another disk mounted
    /// at the same path never matches.
    public var volume: String
    /// The folder's own modification date when it was measured.
    public var mtime: TimeInterval
    public var bytes: Int64
    public var files: Int
    public var folders: Int
    /// False when the walk hit its budget: `bytes` is then a lower bound.
    public var complete: Bool
    /// The walk finished, but some folder below could not be read.
    public var hasUnreadable: Bool
    public var used: TimeInterval

    public init(
      path: String, volume: String, mtime: TimeInterval, bytes: Int64, files: Int, folders: Int,
      complete: Bool, hasUnreadable: Bool = false,
      used: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) {
      self.path = path
      self.parent = (path as NSString).deletingLastPathComponent
      self.volume = volume
      self.mtime = mtime
      self.bytes = bytes
      self.files = files
      self.folders = folders
      self.complete = complete
      self.hasUnreadable = hasUnreadable
      self.used = used
    }

    /// The `complete` column: 0 a lower bound, 1 the whole folder, 2 a
    /// finished walk past folders that could not be read.
    fileprivate var completeness: Int64 { complete ? (hasUnreadable ? 2 : 1) : 0 }
  }

  static let table = "folder_sizes"
  static let schemaVersion = 1
  /// Beyond this many rows the least recently shown go (≈ 120 bytes each).
  public static let defaultCapacity = 100_000
  /// Rows not shown for this long are dropped at launch.
  public static let maxAge: TimeInterval = 90 * 24 * 3_600

  private let database: SQLiteDatabase
  public let capacity: Int

  /// Opens the store; a damaged file is recreated (it is a cache).
  public init(fileURL: URL, capacity: Int = FolderSizeStore.defaultCapacity) throws {
    database = try SQLiteDatabase(fileURL: fileURL, recreateIfDamaged: true)
    self.capacity = max(1, capacity)
    try Self.prepareSchema(database)
  }

  /// The cache database of this app: `~/Library/Caches/<bundle id>/Cache.sqlite`.
  public static var defaultURL: URL {
    let caches =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
    let folder = Bundle.main.bundleIdentifier ?? AppIdentity.systemName
    return caches.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(
      "Cache.sqlite")
  }

  private static func prepareSchema(_ database: SQLiteDatabase) throws {
    guard try database.version(of: table) != schemaVersion else { return }
    try database.transaction {
      try database.execute("DROP TABLE IF EXISTS \(table)")
      try database.execute(
        """
        CREATE TABLE \(table) (
          path TEXT PRIMARY KEY, parent TEXT NOT NULL, volume TEXT NOT NULL, mtime REAL NOT NULL,
          bytes INTEGER NOT NULL, files INTEGER NOT NULL, folders INTEGER NOT NULL,
          complete INTEGER NOT NULL, used REAL NOT NULL)
        """)
      try database.execute("CREATE INDEX \(table)_parent ON \(table)(parent)")
      try database.execute("CREATE INDEX \(table)_used ON \(table)(used)")
      try database.setVersion(schemaVersion, of: table)
    }
  }

  // MARK: Reading

  /// Rows of the folders directly inside `parent`, plus `parent` itself.
  public func rows(parent: String) throws -> [Row] {
    var found: [Row] = []
    try database.query(
      """
      SELECT path, volume, mtime, bytes, files, folders, complete, used FROM \(Self.table)
      WHERE parent = ? OR path = ?
      """, [.text(parent), .text(parent)]
    ) { row in
      found.append(
        Row(
          path: row.text(0), volume: row.text(1), mtime: row.double(2), bytes: row.int(3),
          files: Int(row.int(4)), folders: Int(row.int(5)), complete: row.int(6) != 0,
          hasUnreadable: row.int(6) == 2,
          used: row.double(7)))
    }
    return found
  }

  public func count() throws -> Int {
    var total = 0
    try database.query("SELECT COUNT(*) FROM \(Self.table)") { total = Int($0.int(0)) }
    return total
  }

  // MARK: Writing

  /// Inserts or replaces, one transaction for the whole batch.
  public func upsert(_ rows: [Row]) throws {
    guard !rows.isEmpty else { return }
    try database.transaction {
      for row in rows {
        try database.execute(
          """
          INSERT INTO \(Self.table) (path, parent, volume, mtime, bytes, files, folders, complete, used)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(path) DO UPDATE SET parent = excluded.parent, volume = excluded.volume,
            mtime = excluded.mtime, bytes = excluded.bytes, files = excluded.files,
            folders = excluded.folders, complete = excluded.complete, used = excluded.used
          """,
          [
            .text(row.path), .text(row.parent), .text(row.volume), .double(row.mtime),
            .int(row.bytes),
            .int(Int64(row.files)), .int(Int64(row.folders)), .int(row.completeness),
            .double(row.used),
          ])
      }
    }
  }

  /// Marks rows as just shown (feeds eviction).
  public func touch(_ paths: [String], at date: Date = Date()) throws {
    guard !paths.isEmpty else { return }
    try database.transaction {
      for path in paths {
        try database.execute(
          "UPDATE \(Self.table) SET used = ? WHERE path = ?",
          [.double(date.timeIntervalSinceReferenceDate), .text(path)])
      }
    }
  }

  /// Something inside these folders changed: their rows and every ancestor's go.
  public func invalidate(_ paths: [String]) throws {
    let doomed = Array(Self.selfAndAncestors(of: paths))
    guard !doomed.isEmpty else { return }
    try database.transaction {
      for start in stride(from: 0, to: doomed.count, by: Self.deleteBatch) {
        let batch = doomed[start..<min(start + Self.deleteBatch, doomed.count)]
        let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
        try database.execute(
          "DELETE FROM \(Self.table) WHERE path IN (\(marks))", batch.map { .text($0) })
      }
    }
  }

  /// Paths per DELETE: one statement per path made a burst of file-system
  /// events (after sleep, a mount) cost minutes; far below SQLite's limit
  /// on bound values.
  static let deleteBatch = 500

  /// A folder was deleted: its row and everything below it go.
  public func removeSubtree(_ path: String) throws {
    let range = Self.subtreeRange(path)
    try database.execute(
      "DELETE FROM \(Self.table) WHERE path = ? OR (path >= ? AND path < ?)",
      [.text(path), .text(range.lower), .text(range.upper)])
  }

  /// A folder was renamed or moved: its sizes did not change, only its paths.
  /// Rows already at the destination are replaced.
  public func moveSubtree(from source: String, to destination: String) throws {
    guard source != destination else { return }
    let from = Self.subtreeRange(source)
    let to = Self.subtreeRange(destination)
    // SQLite's substr counts characters (Unicode scalars), 1-based; UTF-16
    // units would count an emoji twice and cut every moved path one short.
    let prefixLength = Int64(source.unicodeScalars.count + 1)
    try database.transaction {
      try database.execute(
        "DELETE FROM \(Self.table) WHERE path = ? OR (path >= ? AND path < ?)",
        [.text(destination), .text(to.lower), .text(to.upper)])
      try database.execute(
        """
        UPDATE \(Self.table) SET path = ? || substr(path, ?), parent = ? || substr(parent, ?)
        WHERE path >= ? AND path < ?
        """,
        [
          .text(destination), .int(prefixLength), .text(destination), .int(prefixLength),
          .text(from.lower), .text(from.upper),
        ])
      try database.execute(
        "UPDATE \(Self.table) SET path = ?, parent = ? WHERE path = ?",
        [
          .text(destination), .text((destination as NSString).deletingLastPathComponent),
          .text(source),
        ])
    }
  }

  /// Forgets every row (FSEvents history was lost or the boot volume changed).
  public func removeAll() throws {
    try database.execute("DELETE FROM \(Self.table)")
  }

  // MARK: Bookkeeping values (FSEvents position)

  public func metaValue(_ key: String) throws -> String? {
    var found: String?
    try database.query("SELECT value FROM meta WHERE key = ?", [.text(key)]) { found = $0.text(0) }
    return found
  }

  public func setMetaValue(_ value: String, for key: String) throws {
    try database.execute(
      "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      [.text(key), .text(value)])
  }

  // MARK: Cleanup

  /// Drops rows not shown for `maxAge`, then the least recently shown beyond
  /// `capacity`. Run at launch and when idle.
  public func clean(now: Date = Date()) throws {
    try database.execute(
      "DELETE FROM \(Self.table) WHERE used < ?",
      [.double(now.timeIntervalSinceReferenceDate - Self.maxAge)])
    let excess = try count() - capacity
    guard excess > 0 else { return }
    let victims = excess + capacity / 10  // a tenth of headroom: no clean-up on every insert
    try database.execute(
      """
      DELETE FROM \(Self.table) WHERE path IN (SELECT path FROM \(Self.table) ORDER BY used ASC LIMIT ?)
      """, [.int(Int64(victims))])
  }

  // MARK: Paths

  /// Every path in `paths` and all their ancestors, each once. A chain stops
  /// climbing at the first ancestor already collected (its own ancestors
  /// are in by then), so a burst of changes in one tree costs its size, not
  /// size × depth. Paths are made native first: comparing the bridged
  /// strings the file-system events hand over is many times slower.
  static func selfAndAncestors(of paths: [String]) -> Set<String> {
    var collected = Set<String>()
    for path in paths {
      var cursor = path
      cursor.makeContiguousUTF8()
      while collected.insert(cursor).inserted {
        var parent = (cursor as NSString).deletingLastPathComponent
        if parent.isEmpty || parent == cursor { break }
        parent.makeContiguousUTF8()
        cursor = parent
      }
    }
    return collected
  }

  /// Everything strictly below `path`: from "path/" up to "path0" ('0' is the
  /// byte after '/'), so "/a/b" never catches "/a/bc".
  static func subtreeRange(_ path: String) -> (lower: String, upper: String) {
    let base = path == "/" ? "" : path
    return (base + "/", base + "0")
  }
}
