import SQLite3
import XCTest

/// The database file itself: what its header says about the owner.
final class SQLiteDatabaseTests: XCTestCase {
  var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  /// Bytes 68–71 of a closed database, big-endian, as tools read them.
  private func headerApplicationID(_ url: URL) throws -> Int32 {
    let header = try Data(contentsOf: url).prefix(72)
    XCTAssertEqual(header.count, 72)
    return header.suffix(4).reduce(Int32(0)) { value, byte in value << 8 | Int32(byte) }
  }

  func testANewDatabaseNamesItsOwnerInTheHeader() throws {
    let url = folder.appendingPathComponent("new.sqlite")
    var database: SQLiteDatabase? = try SQLiteDatabase(fileURL: url, recreateIfDamaged: false)
    XCTAssertNotNil(database)
    database = nil  // closing checkpoints the WAL into the file
    XCTAssertEqual(try headerApplicationID(url), SQLiteDatabase.applicationID)
  }

  func testADatabaseMadeBeforeGetsItOnTheNextOpen() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("old.sqlite")
    var raw: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
    XCTAssertEqual(sqlite3_exec(raw, "CREATE TABLE t (x)", nil, nil, nil), SQLITE_OK)
    sqlite3_close(raw)
    XCTAssertEqual(try headerApplicationID(url), 0)
    var database: SQLiteDatabase? = try SQLiteDatabase(fileURL: url, recreateIfDamaged: false)
    XCTAssertNotNil(database)
    database = nil
    XCTAssertEqual(try headerApplicationID(url), SQLiteDatabase.applicationID)
  }
}
