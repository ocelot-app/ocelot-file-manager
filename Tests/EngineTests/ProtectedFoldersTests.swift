import UniformTypeIdentifiers
import XCTest

/// Home's guarded folders: a listing reads no tags of them and their icons
/// come from their type, so opening Home raises no privacy question.
final class ProtectedFoldersTests: XCTestCase {
  private let home = "/Users/someone"

  func testHomesGuardedFoldersGetTheirTypeIcons() {
    XCTAssertEqual(
      ProtectedFolders.icon(for: "/Users/someone/Desktop", home: home),
      .type("com.apple.desktop-folder"))
    XCTAssertEqual(
      ProtectedFolders.icon(for: "/Users/someone/Downloads/", home: home),
      .type("com.apple.downloads-folder"))
    XCTAssertEqual(ProtectedFolders.icon(for: "/Users/someone/.Trash", home: home), .trash)
  }

  func testTheSameNamesElsewhereAreOrdinaryFolders() {
    XCTAssertNil(ProtectedFolders.icon(for: "/Users/someone/Projects/Desktop", home: home))
    XCTAssertNil(ProtectedFolders.icon(for: "/Volumes/Disk/Documents", home: home))
    XCTAssertNil(ProtectedFolders.icon(for: "/Users/someone/Pictures", home: home))
  }

  func testEveryIconTypeIsOneTheSystemKnows() {
    for case .type(let identifier) in ProtectedFolders.homeFolders.values {
      XCTAssertNotNil(UTType(identifier), "\(identifier) is not a declared type")
    }
  }

  func testTagsAreReadExceptForGuardedHomeFolders() {
    XCTAssertFalse(ProtectedFolders.readsTags(of: "Documents", in: home, home: home))
    XCTAssertFalse(ProtectedFolders.readsTags(of: "Music", in: home, home: home))
    XCTAssertTrue(
      ProtectedFolders.readsTags(of: "Documents", in: "/Users/someone/Work", home: home))
    XCTAssertTrue(ProtectedFolders.readsTags(of: "Projects", in: home, home: home))
  }

  func testOnlyMountsDirectlyInTheFolderAreAvoided() {
    let mounts = ["/Users/someone/VMShare", "/Volumes/share", "/Users/someone/Work/deep"]
    XCTAssertEqual(
      ProtectedFolders.networkMountNames(in: home, mountPoints: mounts), ["VMShare"])
    XCTAssertEqual(
      ProtectedFolders.networkMountNames(in: "/Volumes", mountPoints: mounts), ["share"])
    XCTAssertEqual(ProtectedFolders.networkMountNames(in: "/tmp", mountPoints: mounts), [])
  }

  /// A folder read by name (it holds a mount point) lists the same entries
  /// with the same values as the batched read.
  func testReadingByNameGivesTheSameEntries() throws {
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    try FileManager.default.createDirectory(
      at: sandbox.root.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: sandbox.root.appendingPathComponent("a.txt"))
    let keys = DirectoryLoader.searchResourceKeys
    let batched = try DirectoryLoader.entries(of: sandbox.root, keys: keys, avoiding: [])
    let byName = try DirectoryLoader.entries(of: sandbox.root, keys: keys, avoiding: ["gone"])
    XCTAssertEqual(
      Set(batched.map(\.lastPathComponent)), Set(byName.map(\.lastPathComponent)))
    for url in byName {
      let values = try url.resourceValues(forKeys: Set(keys))
      XCTAssertNotNil(values.isDirectory, url.lastPathComponent)
    }
  }

  func testAListingStillReadsTagsOfOrdinaryFolders() throws {
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    let folder = sandbox.root.appendingPathComponent("Documents", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try (folder as NSURL).setResourceValue(["Work"] as NSArray, forKey: .tagNamesKey)
    let items = try DirectoryLoader.listingSync(sandbox.root, includeHidden: true).items
    XCTAssertEqual(
      items.first { $0.name == "Documents" }?.tagNames, ["Work"],
      "a folder named Documents outside Home keeps its tags")
  }
}
