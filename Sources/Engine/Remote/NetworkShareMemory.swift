import Foundation

/// The share names each file server listed last, in the user's database
/// (`OcelotFM.sqlite`): a computer that lets Ocelot list its shares only
/// while some share is mounted (a Mac reached with the Apple Account) still
/// shows them, and opening one mounts it. Names only — never an account, a
/// password or a path on this Mac. Every value bound, never interpolated.
public actor NetworkShareMemory {
  static let table = "network_shares"
  static let schemaVersion = 1
  /// More servers than a person browses; the least recently seen go.
  public static let capacity = 100
  /// The names of one server, as JSON: a row bigger than this is not ours.
  static let maxRowBytes = NetworkShare.maxShares * (NetworkShare.maxNameLength + 8)

  private let fileURL: URL?
  private var database: SQLiteDatabase?
  private var opened = false
  /// This run's names, so a database that cannot open still remembers them.
  private var names: [String: [String]] = [:]

  /// `fileURL` nil: names live in memory only (and die with the app).
  public init(fileURL: URL?) {
    self.fileURL = fileURL
  }

  /// The names `server` (its sign-in key) listed last; empty when never seen.
  public func shares(of server: String) -> [String] {
    if let known = names[server] { return known }
    var found: [String] = []
    try? open()?.query("SELECT shares FROM \(Self.table) WHERE server = ?", [.text(server)]) {
      row in
      found = Self.decode(row.text(0))
    }
    names[server] = found
    return found
  }

  /// Keeps what `server` listed now, capped and cleaned like a listing.
  public func remember(_ shares: [String], of server: String, now: Date = Date()) {
    let kept = Self.cleaned(shares)
    guard kept != names[server] else { return }
    names[server] = kept
    guard let data = try? JSONEncoder().encode(kept), data.count <= Self.maxRowBytes,
      let database = open()
    else { return }
    do {
      try database.transaction {
        try database.execute(
          """
          INSERT INTO \(Self.table) (server, shares, seen) VALUES (?, ?, ?)
          ON CONFLICT(server) DO UPDATE SET shares = excluded.shares, seen = excluded.seen
          """,
          [
            .text(server), .text(String(decoding: data, as: UTF8.self)),
            .double(now.timeIntervalSinceReferenceDate),
          ])
        try database.execute(
          """
          DELETE FROM \(Self.table) WHERE server IN (SELECT server FROM \(Self.table) ORDER BY seen DESC LIMIT -1 OFFSET ?)
          """, [.int(Int64(Self.capacity))])
      }
    } catch {
      NSLog("NetworkShareMemory: could not save: %@", String(describing: error))
    }
  }

  /// No empty, oversized or path-like names, no duplicates, at most `maxShares`.
  static func cleaned(_ shares: [String]) -> [String] {
    var seen = Set<String>()
    let valid = shares.filter { name in
      !name.isEmpty && name.count <= NetworkShare.maxNameLength && !name.contains("/")
        && seen.insert(name).inserted
    }
    return Array(valid.prefix(NetworkShare.maxShares))
  }

  static func decode(_ text: String) -> [String] {
    let data = Data(text.utf8)
    guard data.count <= maxRowBytes,
      let decoded = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return cleaned(decoded)
  }

  /// Opens the database once; a failure leaves the names in memory for this run.
  private func open() -> SQLiteDatabase? {
    if opened { return database }
    opened = true
    guard let fileURL else { return nil }
    do {
      let database = try SQLiteDatabase(fileURL: fileURL, recreateIfDamaged: false)
      let version = try database.version(of: Self.table)
      guard version <= Self.schemaVersion else {
        throw FolderViewStore.OpenError.newerSchema(version)
      }
      if version < Self.schemaVersion {
        try database.transaction {
          try database.execute(
            "CREATE TABLE IF NOT EXISTS \(Self.table) (server TEXT PRIMARY KEY, shares TEXT NOT NULL, seen REAL NOT NULL)"
          )
          try database.setVersion(Self.schemaVersion, of: Self.table)
        }
      }
      self.database = database
    } catch {
      NSLog("NetworkShareMemory: share names kept in memory only: %@", String(describing: error))
    }
    return database
  }
}
