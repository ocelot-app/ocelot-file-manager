import XCTest

/// The cache database: one SQLite file in the per-user temp sandbox per test.
final class FolderSizeStoreTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private var databaseURL: URL { sandbox.root.appendingPathComponent("Caches/Cache.sqlite") }

  private func row(
    _ path: String, bytes: Int64 = 10, volume: String = "V1", used: TimeInterval? = nil,
    complete: Bool = true
  ) -> FolderSizeStore.Row {
    FolderSizeStore.Row(
      path: path, volume: volume, mtime: 100, bytes: bytes, files: 1, folders: 0,
      complete: complete,
      used: used ?? Date().timeIntervalSinceReferenceDate)
  }

  func testRowsAreReadPerParentAndSurviveReopening() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL)
    try await store.upsert([
      row("/p"), row("/p/a", bytes: 1), row("/p/b", bytes: 2), row("/p/a/deep"), row("/q/a"),
    ])
    let children = try await store.rows(parent: "/p").map(\.path).sorted()
    XCTAssertEqual(
      children, ["/p", "/p/a", "/p/b"],
      "the folder itself and its direct subfolders, nothing deeper")

    try await store.upsert([row("/p/a", bytes: 99, complete: false)])  // replace, not duplicate
    let reopened = try FolderSizeStore(fileURL: databaseURL)
    let a = try await reopened.rows(parent: "/p").first { $0.path == "/p/a" }
    XCTAssertEqual(a?.bytes, 99)
    XCTAssertEqual(a?.complete, false)
    XCTAssertEqual(a?.volume, "V1")
    let total = try await reopened.count()
    XCTAssertEqual(total, 5)
  }

  func testInvalidateRemovesTheFolderAndItsAncestorsOnly() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL)
    try await store.upsert(["/", "/a", "/a/b", "/a/b/c", "/a/x", "/a/b/c/d"].map { row($0) })
    try await store.invalidate(["/a/b/c"])
    let left = try await Set(
      store.rows(parent: "/a").map(\.path) + store.rows(parent: "/a/b/c").map(\.path))
    XCTAssertEqual(left, ["/a/x", "/a/b/c/d"], "ancestors went, a sibling and a descendant stay")
  }

  func testSubtreeRemovalAndMovesRespectPrefixSiblings() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL)
    try await store.upsert(
      ["/p/a", "/p/a/inner", "/p/a/inner/deep", "/p/ab", "/p/a b"].map { row($0) })
    try await store.moveSubtree(from: "/p/a", to: "/q/renamed")
    let moved = try await store.rows(parent: "/q/renamed").map(\.path).sorted()
    XCTAssertEqual(moved, ["/q/renamed", "/q/renamed/inner"])
    let deep = try await store.rows(parent: "/q/renamed/inner").map(\.path)
    XCTAssertEqual(
      deep.sorted(), ["/q/renamed/inner", "/q/renamed/inner/deep"], "parents were rewritten too")
    let stayed = try await store.rows(parent: "/p").map(\.path).sorted()
    XCTAssertEqual(stayed, ["/p/a b", "/p/ab"], "\"/p/ab\" and \"/p/a b\" are not inside \"/p/a\"")

    try await store.removeSubtree("/q/renamed")
    let afterRemoval = try await store.count()
    XCTAssertEqual(afterRemoval, 2)
  }

  func testCleanDropsOldRowsThenTheLeastRecentlyUsedBeyondCapacity() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL, capacity: 10)
    let now = Date()
    let old = now.timeIntervalSinceReferenceDate - FolderSizeStore.maxAge - 1
    try await store.upsert(
      [row("/stale", used: old)]
        + (0..<15).map { row("/f\($0)", used: now.timeIntervalSinceReferenceDate + Double($0)) })
    try await store.clean(now: now)
    let remaining = try await store.count()
    XCTAssertLessThanOrEqual(remaining, 10)
    let kept = try await store.rows(parent: "/").map(\.path)
    XCTAssertFalse(kept.contains("/stale"))
    XCTAssertTrue(kept.contains("/f14"), "the most recently used survive")
    XCTAssertFalse(kept.contains("/f0"))
  }

  func testNamesThatLookLikeSQLAreJustNames() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL)
    let names = [
      "/x/it's", "/x/a\"b", "/x/'); DROP TABLE folder_sizes; --", "/x/100%_done", "/x/caf\u{E9}",
      "/x/e\u{301}",
    ]
    try await store.upsert(names.map { row($0) })
    let listed = try await store.rows(parent: "/x").map(\.path)
    XCTAssertEqual(Set(listed), Set(names))
    try await store.invalidate(["/x/'); DROP TABLE folder_sizes; --"])
    let total = try await store.count()
    XCTAssertEqual(total, names.count - 1, "the table is still there; one row went")
  }

  func testADamagedFileIsRecreatedAndTheFileIsPrivate() async throws {
    try FileManager.default.createDirectory(
      at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x5A, count: 4_096).write(to: databaseURL)
    let store = try FolderSizeStore(fileURL: databaseURL)
    try await store.upsert([row("/a")])
    let total = try await store.count()
    XCTAssertEqual(total, 1, "garbage was replaced by a fresh cache")
    let mode =
      try FileManager.default.attributesOfItem(atPath: databaseURL.path)[.posixPermissions]
      as? NSNumber
    XCTAssertEqual(
      mode?.intValue, 0o600, "paths of the user's folders are readable by the user only")
  }

  func testAnUnknownSchemaVersionStartsOver() async throws {
    do {
      let store = try FolderSizeStore(fileURL: databaseURL)
      try await store.upsert([row("/a")])
    }
    let database = try SQLiteDatabase(fileURL: databaseURL, recreateIfDamaged: false)
    try database.setVersion(99, of: FolderSizeStore.table)
    let reopened = try FolderSizeStore(fileURL: databaseURL)
    let total = try await reopened.count()
    XCTAssertEqual(total, 0, "a cache table from another version is dropped, never misread")
  }

  func testBookkeepingValuesAndForgettingEverything() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL)
    let missing = try await store.metaValue("fsevents.lastEventID")
    XCTAssertNil(missing)
    try await store.setMetaValue("123", for: "fsevents.lastEventID")
    try await store.setMetaValue("456", for: "fsevents.lastEventID")
    let reopened = try FolderSizeStore(fileURL: databaseURL)
    let value = try await reopened.metaValue("fsevents.lastEventID")
    XCTAssertEqual(value, "456")
    try await reopened.upsert([row("/a"), row("/b")])
    try await reopened.removeAll()
    let total = try await reopened.count()
    XCTAssertEqual(total, 0)
    let kept = try await reopened.metaValue("fsevents.lastEventID")
    XCTAssertEqual(kept, "456", "forgetting sizes keeps the bookkeeping")
  }

  /// A burst of events across one tree: every row at or above a changed
  /// folder goes, in more DELETE batches than one, and nothing beside them.
  func testABurstOfChangesRemovesEveryAffectedRowInBatches() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL, capacity: 10_000)
    let leaves = (0..<(FolderSizeStore.deleteBatch * 2 + 7)).map { "/t/d\($0 % 40)/leaf\($0)" }
    let untouched = (0..<50).map { "/other/\($0)" }
    try await store.upsert((["/", "/t"] + leaves + untouched).map { row($0) })
    let bridged = leaves.map { NSString(string: $0) as String }
    try await store.invalidate(bridged)
    let remaining = try await store.count()
    XCTAssertEqual(remaining, untouched.count, "the leaves, their folders, /t and / go")
  }

  /// Ancestors are collected once per path, however many changes share them.
  func testAncestorsOfManyPathsAreCollectedOnce() {
    let collected = FolderSizeStore.selfAndAncestors(of: ["/a/b/c", "/a/b/d", "/a/x", "/a/b/c"])
    XCTAssertEqual(collected, ["/a/b/c", "/a/b/d", "/a/b", "/a/x", "/a", "/"])
    XCTAssertEqual(FolderSizeStore.selfAndAncestors(of: []), [])
  }

  func testPathHelpers() {
    XCTAssertEqual(FolderSizeStore.subtreeRange("/a").lower, "/a/")
    XCTAssertEqual(FolderSizeStore.subtreeRange("/a").upper, "/a0")
    XCTAssertEqual(FolderSizeStore.subtreeRange("/").lower, "/")
  }

  /// SQLite's substr counts characters: an emoji in the moved folder's path
  /// must not cut the rows below it one character short.
  func testAMoveKeepsPathsWithAstralCharactersWhole() async throws {
    let store = try FolderSizeStore(fileURL: databaseURL)
    try await store.upsert(["/p/📸 Trip", "/p/📸 Trip/day1", "/p/📸 Trip/day1/raw"].map { row($0) })
    try await store.moveSubtree(from: "/p/📸 Trip", to: "/q/Trip")
    let moved = try await store.rows(parent: "/q/Trip").map(\.path).sorted()
    XCTAssertEqual(moved, ["/q/Trip", "/q/Trip/day1"])
    let deep = try await store.rows(parent: "/q/Trip/day1").map(\.path).sorted()
    XCTAssertEqual(deep, ["/q/Trip/day1", "/q/Trip/day1/raw"])
  }
}
