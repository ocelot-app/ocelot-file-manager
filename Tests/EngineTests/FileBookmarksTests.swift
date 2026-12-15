import XCTest

final class FileBookmarksTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testABookmarkFollowsARenameAndTheSavedPathIsOnlyAFallback() throws {
    let original = try sandbox.file("report.txt", bytes: 3)
    let bookmark = FileBookmarks.make(original)
    XCTAssertNotNil(bookmark)
    let renamed = sandbox.root.appendingPathComponent("report-final.txt")
    try FileManager.default.moveItem(at: original, to: renamed)

    let resolved = FileBookmarks.resolve(path: original.path, bookmark: bookmark)
    XCTAssertTrue(resolved.exists)
    XCTAssertEqual(resolved.url.standardizedFileURL, renamed.standardizedFileURL)

    let byPathOnly = FileBookmarks.resolve(path: original.path, bookmark: nil)
    XCTAssertFalse(byPathOnly.exists, "without a bookmark the old path is simply gone")
    XCTAssertEqual(byPathOnly.url.path, original.path, "the saved path stays for display")
  }

  func testDeletedItemsAndHostileBookmarksAreReportedMissing() throws {
    let file = try sandbox.file("gone.txt")
    let bookmark = FileBookmarks.make(file)
    try FileManager.default.removeItem(at: file)
    XCTAssertFalse(FileBookmarks.resolve(path: file.path, bookmark: bookmark).exists)

    let garbage = Data(repeating: 0x7F, count: 300)
    let resolved = FileBookmarks.resolve(path: file.path, bookmark: garbage)
    XCTAssertFalse(resolved.exists)
    XCTAssertEqual(resolved.bookmark, garbage, "unreadable data is kept, never crashed on")

    let huge = Data(count: 1_000_000)
    XCTAssertFalse(
      FileBookmarks.resolve(path: file.path, bookmark: huge).exists,
      "oversized data is never handed to the resolver")
    XCTAssertNil(
      FileBookmarks.make(URL(string: "archive:///a.zip!/x")!), "only files on disk get bookmarks")
  }

  func testAnItemMovedToATrashFolderCountsAsMissing() throws {
    let trash = try sandbox.dir(".Trash")
    let file = try sandbox.file("t.txt")
    let bookmark = FileBookmarks.make(file)
    try FileManager.default.moveItem(at: file, to: trash.appendingPathComponent("t.txt"))
    XCTAssertFalse(FileBookmarks.resolve(path: file.path, bookmark: bookmark).exists)
  }
}
