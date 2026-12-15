import XCTest

/// Stands in for Finder's item class: archived under its name, never instantiated by the reader.
@objc(OcelotFakeListItem)
private final class FakeListItem: NSObject, NSSecureCoding {
  static var supportsSecureCoding: Bool { true }
  let bookmark: Data
  init(bookmark: Data) { self.bookmark = bookmark }
  required init?(coder: NSCoder) { nil }
  func encode(with coder: NSCoder) {
    coder.encode(bookmark, forKey: "Bookmark")
    coder.encode("Some Name", forKey: "Name")
  }
}

/// Finder's sidebar list: a fixture archive written here, with
/// bookmarks made in the sandbox, in both item shapes Finder has used.
final class FinderFavoritesTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func listFile(items: [Any], name: String = "list.sfl3") throws -> URL {
    let archiver = NSKeyedArchiver(requiringSecureCoding: false)
    archiver.setClassName("SFLListItem", for: FakeListItem.self)
    archiver.encode(
      ["items": items, "properties": ["com.apple.LSSharedFileList.ForceTemplateIcons": false]],
      forKey: NSKeyedArchiveRootObjectKey)
    archiver.finishEncoding()
    let url = sandbox.root.appendingPathComponent(name)
    try archiver.encodedData.write(to: url)
    return url
  }

  func testFoldersComeBackInOrderOnceEachWithoutFilesPackagesOrMissingTargets() throws {
    let projects = try sandbox.dir("Projects")
    let photos = try sandbox.dir("Photos")
    let file = try sandbox.file("notes.txt")
    let app = try sandbox.dir("Tool.app")
    let gone = try sandbox.dir("Gone")
    let goneBookmark = try gone.bookmarkData()
    try FileManager.default.removeItem(at: gone)
    let items: [Any] = [
      ["Bookmark": try projects.bookmarkData(), "uuid": UUID().uuidString],  // the dictionary shape
      FakeListItem(bookmark: try photos.bookmarkData()),  // the class shape
      ["Bookmark": try file.bookmarkData()],
      ["Bookmark": try app.bookmarkData()],
      ["Bookmark": goneBookmark],
      ["Bookmark": try projects.bookmarkData()],  // listed twice
      ["Bookmark": Data("not a bookmark".utf8)],
    ]
    let folders = try FinderFavorites.folders(listFiles: [try listFile(items: items)])
    XCTAssertEqual(folders.map(\.lastPathComponent), ["Projects", "Photos"])
    XCTAssertEqual(folders.first?.path, projects.standardizedFileURL.resolvingSymlinksInPath().path)
  }

  func testTheFirstExistingFormatIsReadAndMissingOnesAreSkipped() throws {
    let folder = try sandbox.dir("Work")
    let sfl2 = try listFile(items: [["Bookmark": try folder.bookmarkData()]], name: "list.sfl2")
    let missing = sandbox.root.appendingPathComponent("list.sfl4")
    XCTAssertEqual(
      try FinderFavorites.folders(listFiles: [missing, sfl2]).map(\.lastPathComponent), ["Work"])
    XCTAssertThrowsError(try FinderFavorites.folders(listFiles: [missing])) { error in
      XCTAssertEqual(error as? FinderFavorites.ImportError, .notFound)
    }
  }

  func testGarbageAndOversizedListsAreRefused() throws {
    let garbage = sandbox.root.appendingPathComponent("garbage.sfl3")
    try Data("definitely not a plist".utf8).write(to: garbage)
    XCTAssertThrowsError(try FinderFavorites.folders(listFiles: [garbage])) { error in
      XCTAssertEqual(error as? FinderFavorites.ImportError, .malformed)
    }
    let huge = try sandbox.file("huge.sfl3", bytes: FinderFavorites.maxFileSize + 1)
    XCTAssertThrowsError(try FinderFavorites.folders(listFiles: [huge])) { error in
      XCTAssertEqual(error as? FinderFavorites.ImportError, .malformed, "never read into memory")
    }
    let plainPlist = sandbox.root.appendingPathComponent("plain.sfl3")
    try PropertyListSerialization.data(fromPropertyList: ["items": []], format: .binary, options: 0)
      .write(to: plainPlist)
    XCTAssertThrowsError(
      try FinderFavorites.folders(listFiles: [plainPlist]), "a plist that is no keyed archive")
  }

  func testAnUnreadableListIsReportedAsNoAccess() throws {
    let list = try listFile(items: [])
    XCTAssertEqual(chmod(list.path, 0o000), 0)
    defer { chmod(list.path, 0o644) }
    guard getuid() != 0 else { throw XCTSkip("root reads anything") }
    XCTAssertThrowsError(try FinderFavorites.folders(listFiles: [list])) { error in
      XCTAssertEqual(
        error as? FinderFavorites.ImportError, .noAccess, "what TCC's denial looks like to the app")
    }
  }

  func testTheItemCountIsCapped() throws {
    let blobs: [Any] = (0..<(FinderFavorites.maxItems + 20)).map { index in
      Data("book-\(index)".utf8)
    }
    let data = try PropertyListSerialization.data(
      fromPropertyList: ["$objects": ["$null"] + blobs], format: .binary, options: 0)
    let found = try FinderFavorites.bookmarks(inArchive: data)
    XCTAssertEqual(found.count, FinderFavorites.maxItems)
    XCTAssertEqual(found.first, Data("book-0".utf8), "archive order")
  }

}
