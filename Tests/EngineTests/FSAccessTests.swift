import XCTest

final class FSAccessTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// A long-lived URL caches what it answered, and off the main thread that
  /// cache is never cleared: capacity is asked through a URL with no cache.
  func testCapacityIsAskedThroughAURLWithoutACache() throws {
    let marker = URLResourceKey("ocelot.test.cached")
    var held = sandbox.root
    held.setTemporaryResourceValue(true, forKey: marker)
    XCTAssertEqual(try held.resourceValues(forKeys: [marker]).allValues.count, 1, "cached")
    let fresh = FSAccess.uncached(held)
    XCTAssertEqual(fresh.path, held.path)
    XCTAssertTrue(try fresh.resourceValues(forKeys: [marker]).allValues.isEmpty, "nothing cached")
    XCTAssertNotNil(FSAccess.availableCapacity(for: held))
    XCTAssertNotNil(FSAccess.totalCapacity(for: held))
  }

  func testWritableProbe() throws {
    XCTAssertTrue(FSAccess.isWritableDirectory(sandbox.root))
    let file = try sandbox.file("f.txt")
    XCTAssertFalse(FSAccess.isWritableDirectory(file), "files are not writable directories")
    XCTAssertFalse(FSAccess.isWritableDirectory(sandbox.root.appendingPathComponent("missing")))
    let locked = try sandbox.dir("locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
    }
    XCTAssertFalse(FSAccess.isWritableDirectory(locked))
  }

  func testDirectoryStatsBundle() throws {
    let stats = FSAccess.directoryStats(sandbox.root)
    XCTAssertTrue(stats.isWritable)
    XCTAssertFalse(stats.isVolumeRoot, "a temp folder is never a mount point")
    XCTAssertNil(stats.availableCapacity, "capacity is only gathered at volume roots")
    let root = FSAccess.directoryStats(URL(fileURLWithPath: "/"))
    XCTAssertTrue(root.isVolumeRoot)
    XCTAssertNotNil(root.totalCapacity)
    XCTAssertEqual(
      FSAccess.directoryStats(sandbox.root.appendingPathComponent("missing")),
      FSAccess.DirectoryStats())
  }

  func testTypedPathExpansionAndValidation() throws {
    XCTAssertNil(FSAccess.directoryURL(fromTyped: "   "))
    XCTAssertNil(FSAccess.directoryURL(fromTyped: "relative/path"))
    XCTAssertEqual(FSAccess.directoryURL(fromTyped: "~/")?.path, StandardLocations.home.path)
    XCTAssertEqual(FSAccess.directoryURL(fromTyped: "/usr/../tmp/")?.path, "/tmp")
    XCTAssertTrue(FSAccess.isReadableDirectory(sandbox.root))
    let file = try sandbox.file("f.txt")
    XCTAssertFalse(FSAccess.isReadableDirectory(file))
    XCTAssertFalse(FSAccess.isReadableDirectory(sandbox.root.appendingPathComponent("missing")))
  }

  func testBrowsableFoldersLeaveOutFilesPackagesAndWhatIsGone() throws {
    let folder = try sandbox.dir("folder")
    let package = try sandbox.dir("Tool.app")
    let file = try sandbox.file("a.txt")
    let links = ["to folder", "to package"].map { sandbox.root.appendingPathComponent($0) }
    for (link, target) in zip(links, [folder, package]) {
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    }
    let gone = sandbox.root.appendingPathComponent("gone", isDirectory: true)
    XCTAssertEqual(
      FSAccess.browsableFolders(among: [file, package, links[1], gone, links[0], folder]),
      [links[0], folder])
  }

  /// Another app may name a folder by its number, not by its path.
  func testAFolderNamedByItsNumberIsFoundUnderItsPath() throws {
    let folder = try sandbox.dir("folder")
    let numbered = try XCTUnwrap((folder as NSURL).fileReferenceURL())
    let text = try XCTUnwrap((numbered as NSURL).absoluteString)
    let received = try XCTUnwrap(URL(string: text))
    XCTAssertEqual(
      FSAccess.browsableFolders(among: [received]).map(\.lastPathComponent), ["folder"])
  }
}
