import XCTest

/// iCloud Drive as the user sees it: app folders beside the user's files, the
/// path "iCloud Drive › App", Up from an app folder; tags as places.
final class CloudDriveTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testAppFoldersAreTheContainersWithDocuments() throws {
    let root = try sandbox.dir("Mobile Documents")
    try sandbox.dir("com~apple~CloudDocs", in: root)
    let numbers = try sandbox.dir("com~apple~Numbers", in: root)
    try sandbox.dir("Documents", in: numbers)
    let sketchbook = try sandbox.dir("iCloud~com~example~Sketchbook", in: root)
    try sandbox.dir("Documents", in: sketchbook)
    let privateData = try sandbox.dir("iCloud~com~example~Private", in: root)
    try sandbox.dir("Data", in: privateData)
    try sandbox.file("not-a-container", in: root)
    let folders = CloudDrive.appFolders(includeHidden: false, in: root)
    XCTAssertEqual(
      Set(folders.map(\.name)), ["Numbers", "Sketchbook"],
      "containers without Documents are private data")
    XCTAssertTrue(folders.allSatisfy { $0.isNavigable && $0.url.lastPathComponent == "Documents" })
    XCTAssertEqual(
      CloudDrive.fallbackName(ofContainer: "iCloud~is~workflow~my~workflows"), "workflows")
    XCTAssertEqual(CloudDrive.fallbackName(ofContainer: "plain"), "plain")
  }

  /// Path arithmetic on the real location reads nothing; the segments, which
  /// look the app's name up on disk, are built over a sandbox root.
  func testPathsParentsAndAppFolderRecognition() throws {
    let drive = CloudDrive.drive
    let app = CloudDrive.mobileDocuments.appendingPathComponent(
      "com~apple~Numbers/Documents", isDirectory: true)
    XCTAssertTrue(CloudDrive.isDrive(drive))
    XCTAssertEqual(CloudDrive.container(ofAppFolder: app)?.lastPathComponent, "com~apple~Numbers")
    XCTAssertNil(
      CloudDrive.container(ofAppFolder: drive.appendingPathComponent("Documents")),
      "a Documents folder of the user's own")
    XCTAssertEqual(
      StandardLocations.parent(of: app)?.path, drive.path, "Up from an app's folder is iCloud Drive"
    )

    let root = try sandbox.dir("Mobile Documents")
    let ownDrive = try sandbox.dir("com~apple~CloudDocs", in: root)
    let numbers = try sandbox.dir("com~apple~Numbers/Documents", in: root)
    let deep = numbers.appendingPathComponent("Budgets/2026", isDirectory: true)
    let segments = try XCTUnwrap(CloudDrive.segments(of: deep, in: root))
    XCTAssertEqual(segments.first?.title, String(localized: "iCloud Drive"))
    XCTAssertEqual(segments.first?.url.path, ownDrive.standardizedFileURL.path)
    XCTAssertEqual(segments.map(\.url.lastPathComponent).suffix(2), ["Budgets", "2026"])
    XCTAssertEqual(segments.count, 4, "iCloud Drive › Numbers › Budgets › 2026")
    let own = try XCTUnwrap(
      CloudDrive.segments(of: ownDrive.appendingPathComponent("Taxes", isDirectory: true), in: root)
    )
    XCTAssertEqual(own.map(\.title).last, "Taxes")
    XCTAssertEqual(own.count, 2)
    XCTAssertNil(
      CloudDrive.segments(of: root.appendingPathComponent("com~x~App/Data"), in: root),
      "private data has no iCloud Drive path")
    XCTAssertNil(CloudDrive.segments(of: sandbox.root, in: root))
  }

  func testPlaceURLsAreNeitherFilesNorServers() throws {
    let red = try XCTUnwrap(PlaceURL.url(for: .tag("Red")))
    XCTAssertEqual(red.absoluteString, "place:///tag/Red")
    XCTAssertEqual(PlaceURL.place(of: red), .tag("Red"))
    XCTAssertFalse(RemoteURL.isRemote(red), "a place is not a server: no polling, no uploads")
    XCTAssertNil(StandardLocations.parent(of: red))
    let spaced = try XCTUnwrap(PlaceURL.url(for: .tag("Work Stuff")))
    XCTAssertEqual(PlaceURL.place(of: spaced), .tag("Work Stuff"))
    XCTAssertEqual(PlaceURL.place(of: try XCTUnwrap(PlaceURL.url(for: .recents))), .recents)
    XCTAssertEqual(PlaceURL.place(of: try XCTUnwrap(PlaceURL.url(for: .shared))), .shared)
    XCTAssertNil(PlaceURL.place(of: try XCTUnwrap(URL(string: "place:///tag/"))))
    XCTAssertNil(PlaceURL.place(of: URL(fileURLWithPath: "/recents")))
  }

  func testSharedItemsCountASharedFolderOnce() throws {
    let root = try sandbox.dir("drive")
    let mine = try sandbox.dir("Mine", in: root)
    try sandbox.file("private.txt", in: mine)
    let team = try sandbox.dir("Team", in: root)
    try sandbox.file("inside.txt", in: team)
    let deep = try sandbox.dir("Deep", in: mine)
    try sandbox.file("plan.pdf", in: deep)
    let shared: Set<String> = ["Team", "plan.pdf", "inside.txt"]
    let found = SharedItems.find(in: root, includeHidden: false) {
      shared.contains($0.lastPathComponent)
    }
    XCTAssertEqual(
      Set(found.map(\.name)), ["Team", "plan.pdf"],
      "a shared folder's contents are not listed again")
  }
}

/// Sidebar ▸ Tags: colour tags first, then every other tag A–Z, each once.
final class TagCatalogTests: XCTestCase {
  func testTheSidebarOrder() {
    let order = FinderTags.sidebarOrder(known: [
      "work", "Blue", "  ", "Archive", "WORK", "red", "zeta", "archive",
    ])
    XCTAssertEqual(
      order, FinderTags.colourNames + ["Archive", "work", "zeta"],
      "colours in their fixed order and never twice; text tags A–Z, once whatever their case")
    XCTAssertEqual(FinderTags.sidebarOrder(known: []), FinderTags.colourNames)
  }

  func testTheCatalogAnswersForAFolderSpotlightDoesNotIndex() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    let start = ContinuousClock.now
    let names = await TagCatalog.tagNames(in: sandbox.root)
    XCTAssertTrue(names.isEmpty, "a fresh temp folder carries no indexed tags")
    XCTAssertLessThan(
      ContinuousClock.now - start, .seconds(TagCatalog.timeout + 1), "never waits past its deadline"
    )
  }
}
