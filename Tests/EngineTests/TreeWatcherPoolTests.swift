import XCTest

final class TreeWatcherPoolTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testCapacityEvictsLeastRecentlyUsed() throws {
    let pool = TreeWatcherPool(capacity: 64)
    var dirs: [URL] = []
    for i in 0..<65 { dirs.append(try sandbox.dir("d\(i)")) }

    for dir in dirs.prefix(64) { XCTAssertEqual(pool.claim(dir) { _ in }, .claimed(evicted: nil)) }
    XCTAssertEqual(pool.liveCount, 64)

    // Touch d0 so d1 becomes the LRU victim.
    XCTAssertEqual(pool.claim(dirs[0]) { _ in }, .alreadyWatching)
    let evicted = pool.claim(dirs[64]) { _ in }
    XCTAssertEqual(
      evicted, .claimed(evicted: dirs[1].standardizedFileURL.path),
      "LRU victim is the least recently used path")
    XCTAssertEqual(pool.liveCount, 64, "the cap is a hard budget")
    XCTAssertFalse(pool.isWatching(dirs[1]))
    XCTAssertTrue(pool.isWatching(dirs[0]))
    XCTAssertTrue(pool.isWatching(dirs[64]))

    // Re-claiming an evicted path works and evicts the next LRU (d2).
    XCTAssertEqual(
      pool.claim(dirs[1]) { _ in }, .claimed(evicted: dirs[2].standardizedFileURL.path))
    XCTAssertEqual(pool.liveCount, 64)

    pool.release(dirs[0])
    XCTAssertEqual(pool.liveCount, 63)
    pool.releaseAll()
    XCTAssertEqual(pool.liveCount, 0)
  }

  func testClaimOfMissingPathIsIgnored() {
    let pool = TreeWatcherPool(capacity: 2)
    XCTAssertEqual(pool.claim(sandbox.root.appendingPathComponent("missing")) { _ in }, .failed)
    XCTAssertEqual(pool.liveCount, 0)
  }

  /// An ejected volume's watches go; a sibling whose name starts the same stays.
  func testReleasingAtOrBelowAFolderKeepsItsNeighbours() throws {
    let pool = TreeWatcherPool(capacity: 8)
    let disk = try sandbox.dir("Disk")
    let inner = try sandbox.dir("a/b", in: disk)
    let other = try sandbox.dir("Disk2")
    for url in [disk, inner, other] { pool.claim(url) { _ in } }
    pool.release(atOrBelow: disk)
    XCTAssertFalse(pool.isWatching(disk))
    XCTAssertFalse(pool.isWatching(inner))
    XCTAssertTrue(pool.isWatching(other), "Disk2 is not inside Disk")
  }
}
