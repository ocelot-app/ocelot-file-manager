import XCTest

/// The in-memory side of folder sizes (the disk side is FolderSizeStoreTests).
final class FolderSizeCacheTests: XCTestCase {
  private let result = FolderSizer.Totals(bytes: 1_234, files: 3, folders: 1)
  private let mtime = Date(timeIntervalSinceReferenceDate: 700_000_000.123456)

  func testEntryCountsOnlyForTheModificationDateItWasComputedUnder() {
    let cache = FolderSizeCache()
    cache.store(result, for: "/a/b", mtime: mtime)
    XCTAssertEqual(cache.entry(for: "/a/b", mtime: mtime)?.bytes, 1_234)
    XCTAssertNil(
      cache.entry(for: "/a/b", mtime: mtime.addingTimeInterval(1)), "the folder changed since")
    XCTAssertNil(cache.entry(for: "/a/b", mtime: nil))
    XCTAssertNil(cache.entry(for: "/a/other", mtime: mtime))
  }

  func testALowerBoundIsRememberedAsIncomplete() {
    let cache = FolderSizeCache()
    cache.store(
      FolderSizer.Totals(bytes: 5, files: 1, folders: 0, complete: false), for: "/big", mtime: mtime
    )
    XCTAssertEqual(cache.entry(for: "/big", mtime: mtime)?.complete, false)
  }

  func testAChangeMakesTheFolderAndItsAncestorsStaleButKeepsTheirNumbers() {
    let cache = FolderSizeCache()
    for path in ["/", "/a", "/a/b", "/a/b/c", "/a/x"] {
      cache.store(result, for: path, mtime: mtime)
    }
    cache.markStale("/a/b/c")
    for path in ["/a/b/c", "/a/b", "/a", "/"] {
      XCTAssertEqual(cache.entry(for: path, mtime: mtime)?.stale, true, path)
      XCTAssertEqual(
        cache.entry(for: path, mtime: mtime)?.bytes, 1_234, "still shown until a new number lands")
    }
    XCTAssertEqual(
      cache.entry(for: "/a/x", mtime: mtime)?.stale, false, "a sibling's size did not change")
    cache.store(result, for: "/a", mtime: mtime)
    XCTAssertEqual(cache.entry(for: "/a", mtime: mtime)?.stale, false, "a new number is fresh")

    cache.markSubtreeStale("/a/x")
    XCTAssertEqual(cache.entry(for: "/a/x", mtime: mtime)?.stale, true)
    cache.removeAll()
    XCTAssertEqual(cache.count, 0)
  }

  func testRemoveAndMoveSubtreeNeverTouchAPrefixSibling() {
    let cache = FolderSizeCache()
    for path in ["/p/a", "/p/a/inner", "/p/ab"] { cache.store(result, for: path, mtime: mtime) }
    cache.moveSubtree(from: "/p/a", to: "/q/renamed")
    XCTAssertNotNil(cache.entry(for: "/q/renamed", mtime: mtime))
    XCTAssertNotNil(cache.entry(for: "/q/renamed/inner", mtime: mtime))
    XCTAssertNil(cache.entry(for: "/p/a", mtime: mtime))
    XCTAssertNotNil(cache.entry(for: "/p/ab", mtime: mtime), "\"/p/ab\" is not inside \"/p/a\"")
    cache.removeSubtree("/q/renamed")
    XCTAssertNil(cache.entry(for: "/q/renamed/inner", mtime: mtime))
    XCTAssertNotNil(cache.entry(for: "/p/ab", mtime: mtime))
  }

  func testLeastRecentlyUsedEntriesGoWhenTheCapacityIsExceeded() {
    let cache = FolderSizeCache(capacity: 20)
    for i in 0..<20 { cache.store(result, for: "/f\(i)", mtime: mtime) }
    XCTAssertNotNil(cache.entry(for: "/f0", mtime: mtime))  // a read makes f0 recent again
    cache.store(result, for: "/f20", mtime: mtime)
    XCTAssertLessThanOrEqual(cache.count, 20)
    XCTAssertNotNil(cache.entry(for: "/f0", mtime: mtime), "recently read entries survive")
    XCTAssertNil(cache.entry(for: "/f1", mtime: mtime), "the least recently used entry went first")
  }

  func testConcurrentStoresAndReadsKeepTheInvariant() async {
    let cache = FolderSizeCache(capacity: 50)
    let mtime = self.mtime
    let result = self.result
    await withTaskGroup(of: Void.self) { group in
      for worker in 0..<8 {
        group.addTask {
          for i in 0..<200 {
            cache.store(result, for: "/w\(worker)/\(i)", mtime: mtime)
            _ = cache.entry(for: "/w\(worker)/\(i / 2)", mtime: mtime)
            if i % 50 == 0 { cache.markStale("/w\(worker)/\(i)") }
          }
        }
      }
    }
    XCTAssertLessThanOrEqual(cache.count, 50)
  }
}
