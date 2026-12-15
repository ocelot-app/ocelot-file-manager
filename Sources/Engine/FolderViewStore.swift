import Foundation

/// Every folder's own view, in the user's database
/// `~/Library/Application Support/OcelotFM/OcelotFM.sqlite` — the user's
/// choices, so never the cache database macOS may purge. One row per folder:
/// its path, its identity (volume + file id, when it has one), the view as
/// JSON, and when it was last shown (feeds eviction).
public actor FolderViewStore {
  public enum OpenError: Error, Equatable {
    /// Written by a newer Ocelot: left untouched, views stay in memory this run.
    case newerSchema(Int)
  }

  static let table = "folder_views"
  static let schemaVersion = 1
  /// Beyond this many folders the least recently shown go.
  public static let defaultCapacity = 20_000
  /// A stored view larger than this is not one of ours and is dropped.
  static let maxViewBytes = 64 * 1_024

  private let database: SQLiteDatabase
  public let capacity: Int

  /// Opens the store. A damaged file is renamed aside (kept for the user) and
  /// a fresh one created; a file from a newer Ocelot is not touched.
  public init(fileURL: URL, capacity: Int = FolderViewStore.defaultCapacity) throws {
    database = try Self.openDatabase(fileURL)
    self.capacity = max(1, capacity)
    try Self.clean(database, capacity: self.capacity)
  }

  /// A row the store refuses: the caller learns it was not saved.
  public enum SaveError: Error, Equatable, LocalizedError {
    case tooLarge
    public var errorDescription: String? {
      String(localized: "The settings are too large to save.")
    }
  }

  /// `~/Library/Application Support/OcelotFM/OcelotFM.sqlite`.
  public static var defaultURL: URL {
    PersistenceService.dataFolderURL.appendingPathComponent("\(AppIdentity.systemName).sqlite")
  }

  private static func openDatabase(_ url: URL) throws -> SQLiteDatabase {
    switch usableDatabase(url) {
    case .success(let database):
      return database
    case .failure(let error as OpenError):
      throw error
    case .failure:
      setAside(url)
      let fresh = try SQLiteDatabase(fileURL: url, recreateIfDamaged: false)
      try prepareSchema(fresh)
      return fresh
    }
  }

  /// The database, ready; a failure leaves no connection open, so the file can be moved.
  private static func usableDatabase(_ url: URL) -> Result<SQLiteDatabase, Error> {
    do {
      let database = try SQLiteDatabase(fileURL: url, recreateIfDamaged: false)
      let version = try database.version(of: table)
      if version > schemaVersion { return .failure(OpenError.newerSchema(version)) }
      try prepareSchema(database)
      return .success(database)
    } catch {
      return .failure(error)
    }
  }

  /// "OcelotFM.sqlite" → "OcelotFM.sqlite.damaged-<time>" (with its WAL files):
  /// the user's data is never deleted, only moved out of the way.
  static func setAside(_ url: URL) {
    let stamp = Int(Date().timeIntervalSince1970)
    for suffix in ["", "-wal", "-shm"] {
      let from = URL(fileURLWithPath: url.path + suffix)
      let to = URL(fileURLWithPath: url.path + ".damaged-\(stamp)" + suffix)
      guard FileManager.default.fileExists(atPath: from.path) else { continue }
      do {
        try FileManager.default.moveItem(at: from, to: to)
      } catch {
        NSLog(
          "FolderViewStore: could not set aside %@: %@", from.lastPathComponent,
          String(describing: error))
      }
    }
  }

  private static func prepareSchema(_ database: SQLiteDatabase) throws {
    guard try database.version(of: table) < schemaVersion else { return }
    try database.transaction {
      try database.execute(
        """
        CREATE TABLE IF NOT EXISTS \(table) (
          path TEXT PRIMARY KEY, volume TEXT, file_id INTEGER, view TEXT NOT NULL, used REAL NOT NULL)
        """)
      try database.execute(
        "CREATE INDEX IF NOT EXISTS \(table)_identity ON \(table)(volume, file_id)")
      try database.execute("CREATE INDEX IF NOT EXISTS \(table)_used ON \(table)(used)")
      try database.setVersion(schemaVersion, of: table)
    }
  }

  // MARK: Reading

  /// The folder's own view, or nil when it follows the default. Found by path;
  /// a path now holding ANOTHER folder forgets the old view; a folder renamed
  /// or moved since is found by its identity and its row follows it.
  public func view(at path: String, identity: FolderIdentity?, now: Date = Date()) throws
    -> FolderView?
  {
    if let row = try row(where: "path = ?", [.text(path)]) {
      if let identity, let stored = row.identity, stored != identity {
        try remove(path: path)
      } else {
        try touch(path, now: now)
        return try decoded(row, path: path)
      }
    }
    guard let identity,
      let row = try row(
        where: "volume = ? AND file_id = ?",
        [.text(identity.volume), .int(identity.fileID)])
    else { return nil }
    try database.execute(
      "UPDATE \(Self.table) SET path = ?, used = ? WHERE path = ?",
      [.text(path), .double(now.timeIntervalSinceReferenceDate), .text(row.path)])
    return try decoded(row, path: path)
  }

  public func count() throws -> Int {
    var total = 0
    try database.query("SELECT COUNT(*) FROM \(Self.table)") { total = Int($0.int(0)) }
    return total
  }

  private struct StoredRow {
    var path: String
    var identity: FolderIdentity?
    var json: String
  }

  private func row(where condition: String, _ values: [SQLiteDatabase.Value]) throws -> StoredRow? {
    var found: StoredRow?
    try database.query(
      "SELECT path, volume, file_id, view FROM \(Self.table) WHERE \(condition) LIMIT 1", values
    ) { row in
      let volume = row.text(1)
      let identity = volume.isEmpty ? nil : FolderIdentity(volume: volume, fileID: row.int(2))
      found = StoredRow(path: row.text(0), identity: identity, json: row.text(3))
    }
    return found
  }

  /// A row that is not a view we can read is dropped, so it never comes back.
  private func decoded(_ row: StoredRow, path: String) throws -> FolderView? {
    let data = Data(row.json.utf8)
    guard data.count <= Self.maxViewBytes,
      let view = try? JSONDecoder().decode(FolderView.self, from: data)
    else {
      try remove(path: path)
      return nil
    }
    return view.sanitized()
  }

  private func touch(_ path: String, now: Date) throws {
    try database.execute(
      "UPDATE \(Self.table) SET used = ? WHERE path = ?",
      [.double(now.timeIntervalSinceReferenceDate), .text(path)])
  }

  // MARK: Writing

  /// Stores the folder's own view. Another row of the same folder (an old
  /// path not looked up since a move) goes, so a folder has one row.
  public func save(
    _ view: FolderView, at path: String, identity: FolderIdentity?, now: Date = Date()
  ) throws {
    let data = try JSONEncoder().encode(view.sanitized())
    guard data.count <= Self.maxViewBytes else { throw SaveError.tooLarge }
    let json = String(decoding: data, as: UTF8.self)
    let volume: SQLiteDatabase.Value = identity.map { .text($0.volume) } ?? .null
    let fileID: SQLiteDatabase.Value = identity.map { .int($0.fileID) } ?? .null
    try database.transaction {
      if let identity {
        try database.execute(
          "DELETE FROM \(Self.table) WHERE volume = ? AND file_id = ? AND path != ?",
          [.text(identity.volume), .int(identity.fileID), .text(path)])
      }
      try database.execute(
        """
        INSERT INTO \(Self.table) (path, volume, file_id, view, used) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET volume = excluded.volume, file_id = excluded.file_id,
          view = excluded.view, used = excluded.used
        """,
        [.text(path), volume, fileID, .text(json), .double(now.timeIntervalSinceReferenceDate)])
    }
    try Self.clean(database, capacity: capacity)
  }

  public func remove(path: String) throws {
    try database.execute("DELETE FROM \(Self.table) WHERE path = ?", [.text(path)])
  }

  /// "Apply to All Folders": every folder follows the default again.
  public func removeAll() throws {
    try database.execute("DELETE FROM \(Self.table)")
  }

  /// The least recently shown beyond `capacity` go, with a tenth of headroom
  /// so the clean-up does not run on every save.
  private static func clean(_ database: SQLiteDatabase, capacity: Int) throws {
    var total = 0
    try database.query("SELECT COUNT(*) FROM \(table)") { total = Int($0.int(0)) }
    let excess = total - capacity
    guard excess > 0 else { return }
    try database.execute(
      """
      DELETE FROM \(table) WHERE path IN (SELECT path FROM \(table) ORDER BY used ASC LIMIT ?)
      """, [.int(Int64(excess + capacity / 10))])
  }
}
