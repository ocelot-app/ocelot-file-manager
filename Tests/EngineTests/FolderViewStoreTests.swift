import XCTest

/// Every folder's own view in the user's database: lookup by path
/// and by identity, replaced folders, the cap, damaged and newer files,
/// hostile stored values.
final class FolderViewStoreTests: XCTestCase {
  var root: URL!
  var databaseURL: URL { root.appendingPathComponent("OcelotFM.sqlite") }
  let bySize = FolderView(
    mode: "list", iconSide: 0, sortField: "size", ascending: false,
    columns: FolderView.Columns(visibility: ["kind": false], order: ["size"], widths: ["name": 0.5])
  )
  let a = FolderIdentity(volume: "VOLUME-A", fileID: 42)
  let b = FolderIdentity(volume: "VOLUME-A", fileID: 43)

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  func testAViewIsFoundByItsPathAndRemoved() async throws {
    let store = try FolderViewStore(fileURL: databaseURL)
    try await store.save(bySize, at: "/Work", identity: nil)
    let found = try await store.view(at: "/Work", identity: nil)
    XCTAssertEqual(found, bySize)
    let elsewhere = try await store.view(at: "/Other", identity: nil)
    XCTAssertNil(elsewhere)
    try await store.remove(path: "/Work")
    let removed = try await store.view(at: "/Work", identity: nil)
    XCTAssertNil(removed)
  }

  func testARenamedFolderIsFoundByItsIdentityAndTheRowFollowsIt() async throws {
    let store = try FolderViewStore(fileURL: databaseURL)
    try await store.save(bySize, at: "/Old", identity: a)
    let renamed = try await store.view(at: "/New", identity: a)
    XCTAssertEqual(renamed, bySize)
    let atOldPath = try await store.view(at: "/Old", identity: nil)
    XCTAssertNil(atOldPath, "one row per folder: it moved with the folder")
    let count = try await store.count()
    XCTAssertEqual(count, 1)
  }

  func testAFolderReplacedAtTheSamePathStartsFromTheDefault() async throws {
    let store = try FolderViewStore(fileURL: databaseURL)
    try await store.save(bySize, at: "/Work", identity: a)
    let replaced = try await store.view(at: "/Work", identity: b)
    XCTAssertNil(replaced, "another folder now lives at this path")
    let count = try await store.count()
    XCTAssertEqual(count, 0, "the stale row is forgotten")
  }

  func testSavingAtANewPathDropsTheFoldersOldRow() async throws {
    let store = try FolderViewStore(fileURL: databaseURL)
    try await store.save(bySize, at: "/Old", identity: a)
    try await store.save(bySize, at: "/New", identity: a)
    let count = try await store.count()
    XCTAssertEqual(count, 1)
  }

  func testTheLeastRecentlyShownGoBeyondTheCap() async throws {
    let store = try FolderViewStore(fileURL: databaseURL, capacity: 10)
    let start = Date(timeIntervalSinceReferenceDate: 1_000)
    for index in 0..<10 {
      try await store.save(
        bySize, at: "/F\(index)", identity: nil, now: start.addingTimeInterval(Double(index)))
    }
    // shown again: recent
    _ = try await store.view(at: "/F0", identity: nil, now: start.addingTimeInterval(100))
    try await store.save(bySize, at: "/F10", identity: nil, now: start.addingTimeInterval(200))
    let count = try await store.count()
    XCTAssertLessThanOrEqual(count, 10)
    let kept = try await store.view(at: "/F0", identity: nil)
    XCTAssertNotNil(kept, "shown lately: kept")
    let dropped = try await store.view(at: "/F1", identity: nil)
    XCTAssertNil(dropped, "the least recently shown went first")
  }

  func testADamagedFileIsSetAsideAndAFreshOneCreated() async throws {
    try Data("not a database at all".utf8).write(to: databaseURL)
    let store = try FolderViewStore(fileURL: databaseURL)
    try await store.save(bySize, at: "/Work", identity: nil)
    let found = try await store.view(at: "/Work", identity: nil)
    XCTAssertEqual(found, bySize)
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
    let aside = try XCTUnwrap(
      names.first {
        $0.hasPrefix("OcelotFM.sqlite.damaged-") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm")
      })
    XCTAssertEqual(
      try String(contentsOf: root.appendingPathComponent(aside), encoding: .utf8),
      "not a database at all",
      "the user's file is kept, never deleted")
  }

  func testAFileFromANewerOcelotIsLeftAlone() async throws {
    do {
      let store = try FolderViewStore(fileURL: databaseURL)
      try await store.save(bySize, at: "/Work", identity: nil)
    }
    do {
      let database = try SQLiteDatabase(fileURL: databaseURL, recreateIfDamaged: false)
      try database.setVersion(99, of: FolderViewStore.table)
    }
    XCTAssertThrowsError(try FolderViewStore(fileURL: databaseURL)) { error in
      XCTAssertEqual(error as? FolderViewStore.OpenError, .newerSchema(99))
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
    XCTAssertFalse(
      names.contains { $0.contains("damaged") },
      "nothing set aside: the newer app still finds its data")
  }

  func testAStoredRowThatIsNotAViewIsDropped() async throws {
    do {
      let store = try FolderViewStore(fileURL: databaseURL)
      try await store.save(bySize, at: "/Work", identity: nil)
    }
    do {
      let database = try SQLiteDatabase(fileURL: databaseURL, recreateIfDamaged: false)
      try database.execute(
        "UPDATE \(FolderViewStore.table) SET view = ? WHERE path = ?",
        [.text("{\"mode\": 7"), .text("/Work")])
    }
    let store = try FolderViewStore(fileURL: databaseURL)
    let found = try await store.view(at: "/Work", identity: nil)
    XCTAssertNil(found)
    let count = try await store.count()
    XCTAssertEqual(count, 0, "never read again")
  }

  func testHostileValuesAreClampedBeforeUse() {
    var widths: [String: Double] = [
      "name": .nan, "size": .infinity, "kind": 0.3, "tags": 0, "huge": 7,
    ]
    for index in 0..<(FolderView.maxColumns * 2) { widths["plugin:c\(index)"] = 0.1 }
    let longID = String(repeating: "x", count: FolderView.maxIDLength + 1)
    let hostile = FolderView(
      mode: String(repeating: "m", count: 1_000), iconSide: -.infinity, sortField: "size",
      ascending: true,
      columns: FolderView.Columns(
        visibility: [longID: true, "kind": false],
        order: ["size", "size", longID] + (0..<500).map { "c\($0)" },
        widths: widths))
    let clean = hostile.sanitized()
    XCTAssertEqual(clean.mode, "")
    XCTAssertEqual(clean.iconSide, 0)
    XCTAssertEqual(clean.columns.visibility, ["kind": false])
    XCTAssertEqual(
      Array(clean.columns.order.prefix(2)), ["size", "c0"], "duplicates and oversized ids dropped")
    XCTAssertLessThanOrEqual(clean.columns.order.count, FolderView.maxColumns)
    XCTAssertLessThanOrEqual(clean.columns.widths.count, FolderView.maxColumns)
    XCTAssertNil(clean.columns.widths["name"])
    XCTAssertNil(clean.columns.widths["size"])
    XCTAssertNil(clean.columns.widths["tags"])
    XCTAssertNil(clean.columns.widths["huge"])
  }

  func testAFolderKeepsItsIdentityWhenRenamedAndALinkHasItsTargets() throws {
    let folder = root.appendingPathComponent("Folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let identity = try XCTUnwrap(FolderIdentity.probe(folder))
    let renamed = root.appendingPathComponent("Renamed", isDirectory: true)
    try FileManager.default.moveItem(at: folder, to: renamed)
    XCTAssertEqual(FolderIdentity.probe(renamed), identity)
    let link = root.appendingPathComponent("Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: renamed)
    XCTAssertEqual(FolderIdentity.probe(link), identity, "a link to a folder shows that folder")
    let file = root.appendingPathComponent("file.txt")
    try Data().write(to: file)
    XCTAssertNil(FolderIdentity.probe(file), "files have no folder view")
    XCTAssertNil(FolderIdentity.probe(root.appendingPathComponent("gone")))
    XCTAssertNil(FolderIdentity.probe(URL(string: "https://example.com/folder")!))
  }
}
