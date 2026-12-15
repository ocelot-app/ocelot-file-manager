import Foundation
import SQLite3

/// A small wrapper over the system SQLite (the library ships with macOS, so
/// it adds no dependency). One connection, used by ONE
/// owner at a time — the stores that hold it are actors. Every value goes
/// in through binding, never through string interpolation into SQL.
///
/// Each feature owns its tables and their version in `meta`; a cache store
/// that finds an unknown version (or a damaged file) simply starts over.
final class SQLiteDatabase {
  enum Failure: Error, Equatable {
    case open(String)
    case statement(String)
    case step(String)
  }

  private var handle: OpaquePointer?
  let fileURL: URL

  /// Opens (or creates) the database. A file that is not a database, or is
  /// damaged, is deleted and recreated when `recreateIfDamaged` — only ever
  /// for caches, whose content can be computed again.
  init(fileURL: URL, recreateIfDamaged: Bool) throws {
    self.fileURL = fileURL
    do {
      try open()
      try check()
    } catch {
      close()
      guard recreateIfDamaged else { throw error }
      Self.removeFiles(of: fileURL)
      try open()
      try check()
    }
  }

  deinit { close() }

  private func open() throws {
    let fm = FileManager.default
    try fm.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Created by us first, owner-only: SQLite gives its WAL files the same mode.
    if !fm.fileExists(atPath: fileURL.path) {
      fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
    }
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
    guard sqlite3_open_v2(fileURL.path, &handle, flags, nil) == SQLITE_OK else {
      throw Failure.open(message)
    }
    sqlite3_busy_timeout(handle, Self.busyTimeoutMilliseconds)
    try execute("PRAGMA journal_mode=WAL")
    try execute("PRAGMA application_id=\(Self.applicationID)")
    try execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
  }

  /// A file that merely has the right name but holds garbage fails here, not later.
  private func check() throws {
    try query("PRAGMA quick_check") { _ in }
  }

  private func close() {
    if let handle { sqlite3_close_v2(handle) }
    handle = nil
  }

  /// Two windows of the same app never write at once (one actor), but a
  /// second app instance might: wait this long for its lock before failing.
  private static let busyTimeoutMilliseconds: Int32 = 1_000

  /// The header field SQLite keeps for the program that owns a file (bytes
  /// 68–71): tools that recognise files by their header tell these databases
  /// from any other SQLite file. Set on every open, so files made before it
  /// carry it too.
  static let applicationID: Int32 = 313_372_323

  static func removeFiles(of url: URL) {
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(atPath: url.path + suffix)
    }
  }

  var message: String {
    handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
  }

  // MARK: Statements

  enum Value {
    case int(Int64)
    case double(Double)
    case text(String)
    case null
  }

  /// Read side of one result row.
  struct Row {
    fileprivate let statement: OpaquePointer
    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func text(_ column: Int32) -> String {
      guard let bytes = sqlite3_column_text(statement, column) else { return "" }
      return String(cString: bytes)
    }
  }

  func execute(_ sql: String, _ values: [Value] = []) throws {
    try query(sql, values) { _ in }
  }

  func query(_ sql: String, _ values: [Value] = [], row: (Row) throws -> Void) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw Failure.statement(message)
    }
    defer { sqlite3_finalize(statement) }
    try bind(values, to: statement)
    while true {
      let result = sqlite3_step(statement)
      if result == SQLITE_DONE { return }
      guard result == SQLITE_ROW else { throw Failure.step(message) }
      try row(Row(statement: statement))
    }
  }

  /// Several writes as one transaction (one fsync instead of one per row).
  func transaction(_ body: () throws -> Void) throws {
    try execute("BEGIN IMMEDIATE")
    do {
      try body()
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  /// SQLite copies bound text immediately (SQLITE_TRANSIENT).
  private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private func bind(_ values: [Value], to statement: OpaquePointer) throws {
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      let result: Int32
      switch value {
      case .int(let number): result = sqlite3_bind_int64(statement, index, number)
      case .double(let number): result = sqlite3_bind_double(statement, index, number)
      case .text(let text): result = sqlite3_bind_text(statement, index, text, -1, Self.transient)
      case .null: result = sqlite3_bind_null(statement, index)
      }
      guard result == SQLITE_OK else { throw Failure.statement(message) }
    }
  }

  // MARK: Table versions

  /// The stored schema version of `table` (0 when never created).
  func version(of table: String) throws -> Int {
    var found = 0
    try query("SELECT value FROM meta WHERE key = ?", [.text("version." + table)]) { row in
      found = Int(row.text(0)) ?? 0
    }
    return found
  }

  func setVersion(_ version: Int, of table: String) throws {
    try execute(
      "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      [.text("version." + table), .text(String(version))])
  }
}
