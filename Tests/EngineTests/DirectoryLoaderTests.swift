import XCTest

final class DirectoryLoaderTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func populate() throws {
    try sandbox.dir("Folder")
    try sandbox.file("notes.txt", bytes: 5)
    try sandbox.file(".hidden")
    try sandbox.dir("Sample.app")
    try FileManager.default.createSymbolicLink(
      at: sandbox.root.appendingPathComponent("link"),
      withDestinationURL: sandbox.root.appendingPathComponent("notes.txt"))
  }

  func testLoadCountsAndFlags() async throws {
    try populate()
    let items = try await DirectoryLoader().listing(sandbox.root, includeHidden: true).items
    let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
    XCTAssertEqual(items.count, 5)

    let folder = try XCTUnwrap(byName["Folder"])
    XCTAssertTrue(folder.isDirectory)
    XCTAssertTrue(folder.isNavigable)
    XCTAssertEqual(folder.kindDescription, "Folder")

    let notes = try XCTUnwrap(byName["notes.txt"])
    XCTAssertFalse(notes.isDirectory)
    XCTAssertEqual(notes.size, 5)
    XCTAssertEqual(notes.contentTypeIdentifier, "public.plain-text")
    XCTAssertNotNil(notes.modified)
    XCTAssertEqual(notes.id, notes.url.path)

    let hidden = try XCTUnwrap(byName[".hidden"])
    XCTAssertTrue(hidden.isHidden)

    let app = try XCTUnwrap(byName["Sample.app"])
    XCTAssertTrue(app.isDirectory)
    XCTAssertTrue(app.isPackage, "a directory named *.app must be reported as a package")
    XCTAssertFalse(app.isNavigable)

    let link = try XCTUnwrap(byName["link"])
    XCTAssertTrue(link.isSymlink)
  }

  func testHiddenFilteringIsDoneInEngine() async throws {
    try populate()
    let visible = try await DirectoryLoader().listing(sandbox.root, includeHidden: false).items
    XCTAssertEqual(visible.count, 4)
    XCTAssertFalse(visible.contains { $0.name == ".hidden" })
  }

  func testChflagsHiddenIsHidden() async throws {
    let url = try sandbox.file("flagged.txt")
    var values = URLResourceValues()
    values.isHidden = true
    var mutable = url
    try mutable.setResourceValues(values)
    let visible = try await DirectoryLoader().listing(sandbox.root, includeHidden: false).items
    XCTAssertTrue(
      visible.isEmpty, "isHidden resource flag must hide the file even without a dot prefix")
  }

  func testMissingDirectoryThrows() async {
    let missing = sandbox.root.appendingPathComponent("nope")
    do {
      _ = try await DirectoryLoader().listing(missing, includeHidden: true).items
      XCTFail("expected an error")
    } catch {
      XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
    }
  }

  func testLocalProviderListsCreatesAndCopies() async throws {
    try sandbox.file("a.txt")
    let provider = LocalFileSystemProvider()
    let items = try await provider.list(sandbox.root, includeHidden: false)
    XCTAssertEqual(items.map(\.name), ["a.txt"])
    let created = try await provider.createFolder(in: sandbox.root, name: "x")
    XCTAssertTrue(sandbox.exists(created))
    let copies = try await provider.copy([created], into: sandbox.root)
    XCTAssertEqual(copies.map(\.lastPathComponent), ["x 2"])
  }

  func testProviderRegistryResolvesByScheme() throws {
    let registry = ProviderRegistry([LocalFileSystemProvider()])
    XCTAssertEqual(registry.resolve(sandbox.root)?.scheme, "file")
    let remote = try XCTUnwrap(URL(string: "sftp://host/path"))
    XCTAssertNil(registry.resolve(remote))
    XCTAssertThrowsError(try registry.require(remote)) { error in
      XCTAssertEqual(error as? FileSystemError, .noProvider(scheme: "sftp"))
    }
  }
}

final class DeferredTagsTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testSmallFolderReadsTagsInlineAndBackfillFindsTaggedItems() throws {
    let a = try sandbox.file("a.txt")
    try sandbox.file("b.txt")
    try (a as NSURL).setResourceValue(["Green"] as NSArray, forKey: .tagNamesKey)
    let listing = try DirectoryLoader.listingSync(sandbox.root, includeHidden: false)
    XCTAssertFalse(listing.tagsDeferred)
    XCTAssertEqual(listing.items.first { $0.name == "a.txt" }?.tagNames, ["Green"])

    let untagged = listing.items.map { $0.withTags([]) }
    let backfilled = try DirectoryLoader.taggedItems(in: untagged)
    XCTAssertEqual(backfilled.map(\.name), ["a.txt"], "only items that carry tags come back")
    XCTAssertEqual(backfilled.first?.tagNames, ["Green"])
  }
}
