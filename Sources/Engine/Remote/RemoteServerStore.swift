import Foundation

/// Saved servers in the user's database (`OcelotFM.sqlite`): one row per
/// server, the record as JSON, every value bound. Passwords are never here.
actor RemoteServerStore {
  static let table = "remote_servers"
  static let schemaVersion = 1
  /// More servers than a sidebar can show; the oldest go beyond it.
  static let capacity = 200
  /// A record is a few hundred bytes; a row bigger than this is not ours.
  static let maxRowBytes = 16 * 1_024

  private let database: SQLiteDatabase

  init(fileURL: URL) throws {
    let database = try SQLiteDatabase(fileURL: fileURL, recreateIfDamaged: false)
    let version = try database.version(of: Self.table)
    guard version <= Self.schemaVersion else {
      throw FolderViewStore.OpenError.newerSchema(version)
    }
    if version < Self.schemaVersion {
      try database.transaction {
        try database.execute(
          "CREATE TABLE IF NOT EXISTS \(Self.table) (id TEXT PRIMARY KEY, server TEXT NOT NULL, created REAL NOT NULL)"
        )
        try database.setVersion(Self.schemaVersion, of: Self.table)
      }
    }
    self.database = database
  }

  enum Failure: Error, Equatable, LocalizedError {
    /// The encoded server does not fit a row even with its fields capped.
    case rowTooLarge
    var errorDescription: String? {
      String(localized: "The server's details are too long to save.")
    }
  }

  /// Oldest first (the order they were added). A row that does not decode
  /// (written by a newer build, say) is skipped, never deleted: the user's
  /// server and its Keychain secret stay for the build that understands them.
  func all() throws -> [RemoteServer] {
    var servers: [RemoteServer] = []
    var skipped = 0
    try database.query("SELECT id, server FROM \(Self.table) ORDER BY created ASC") { row in
      let data = Data(row.text(1).utf8)
      if data.count <= Self.maxRowBytes,
        let server = try? JSONDecoder().decode(RemoteServer.self, from: data)
      {
        servers.append(server)
      } else {
        skipped += 1
      }
    }
    if skipped > 0 { NSLog("RemoteServerStore: %d saved server(s) could not be read", skipped) }
    return servers
  }

  func save(_ server: RemoteServer) throws {
    var stored = server
    stored.name = String(server.name.prefix(RemoteServer.maxNameLength))
    stored.address = String(server.address.prefix(RemoteServer.maxAddressLength))
    stored.user = String(server.user.prefix(RemoteServer.maxUserLength))
    stored.region = String(server.region.prefix(RemoteServer.maxRegionLength))
    stored.bucket = String(server.bucket.prefix(RemoteServer.maxBucketLength))
    let data = try JSONEncoder().encode(stored)
    guard data.count <= Self.maxRowBytes else { throw Failure.rowTooLarge }
    try database.transaction {
      try database.execute(
        """
        INSERT INTO \(Self.table) (id, server, created) VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET server = excluded.server
        """,
        [
          .text(server.id.uuidString), .text(String(decoding: data, as: UTF8.self)),
          .double(server.created.timeIntervalSinceReferenceDate),
        ])
      try database.execute(
        """
        DELETE FROM \(Self.table) WHERE id IN (SELECT id FROM \(Self.table) ORDER BY created DESC LIMIT -1 OFFSET ?)
        """, [.int(Int64(Self.capacity))])
    }
  }

  func remove(_ id: UUID) throws {
    try database.execute("DELETE FROM \(Self.table) WHERE id = ?", [.text(id.uuidString)])
  }
}
