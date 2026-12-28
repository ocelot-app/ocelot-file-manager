import XCTest

final class FSIdentityTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testHardLinkIsSameFileAndDifferentFilesAreNot() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let link = sandbox.root.appendingPathComponent("a-link.txt")
    try FileManager.default.linkItem(at: a, to: link)
    XCTAssertTrue(FSIdentity.isSameFile(a, link))
    XCTAssertFalse(FSIdentity.isSameFile(a, b))
    XCTAssertFalse(FSIdentity.isSameFile(a, sandbox.root.appendingPathComponent("missing")))
  }

  func testCaseOnlyVariantIsSameFileOnCaseInsensitiveVolume() throws {
    guard try sandbox.isCaseInsensitive() else {
      throw XCTSkip("volume is case-sensitive; case-only identity does not apply")
    }
    let lower = try sandbox.file("Readme.md")
    let upper = sandbox.root.appendingPathComponent("README.MD")
    XCTAssertTrue(FSIdentity.isSameFile(lower, upper))
  }

  /// A destination folder that is a link to another disk is on that disk: a
  /// move into it must copy with progress and Cancel, not take the plain
  /// rename path. /dev, a volume of its own on every Mac, stands in for the
  /// other disk; it is only looked at.
  func testALinkedDestinationCountsByTheVolumeItLeadsTo() throws {
    let system = URL(fileURLWithPath: "/dev", isDirectory: true)
    let file = try sandbox.file("a.txt")
    guard !FSIdentity.sameVolume(file, system) else {
      throw XCTSkip("the temporary folder shares a volume with /dev here")
    }
    let link = sandbox.root.appendingPathComponent("dev link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: system)
    XCTAssertFalse(FSIdentity.sameVolume(file, link), "the folder it leads to is elsewhere")
    XCTAssertTrue(FSIdentity.sameVolume(link, sandbox.root), "a link moved is the link itself")
    XCTAssertTrue(FSIdentity.sameVolume(file, sandbox.root))
  }

  /// What a folder takes with it to the Trash: an item by the place it lies
  /// in, also when the way there goes through a link.
  func testAFolderHoldsALinkByWhereItLiesNotWhereItLeads() throws {
    let folder = try sandbox.dir("folder")
    let inner = try sandbox.dir("inner", in: folder)
    let outside = try sandbox.dir("outside")
    let manager = FileManager.default
    let linkOut = folder.appendingPathComponent("out")
    try manager.createSymbolicLink(at: linkOut, withDestinationURL: outside)
    let linkIn = outside.appendingPathComponent("in")
    try manager.createSymbolicLink(at: linkIn, withDestinationURL: inner)
    let way = sandbox.root.appendingPathComponent("way")
    try manager.createSymbolicLink(at: way, withDestinationURL: folder)

    XCTAssertTrue(FSIdentity.holds(folder, inner))
    XCTAssertTrue(FSIdentity.holds(folder, linkOut), "the link itself lies inside")
    XCTAssertTrue(FSIdentity.holds(folder, way.appendingPathComponent("inner")))
    XCTAssertTrue(FSIdentity.holds(folder, way.appendingPathComponent("out")))
    XCTAssertFalse(FSIdentity.holds(folder, linkIn), "it leads inside but lies outside")
    XCTAssertFalse(FSIdentity.holds(folder, folder), "a folder does not hold itself")
    XCTAssertFalse(FSIdentity.holds(way, inner), "trashing a link leaves what it leads to")
  }

  func testDescendantGuardSeesThroughSymlinksInTheDestination() throws {
    let real = try sandbox.dir("real")
    let inside = try sandbox.dir("sub", in: real)
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    let throughLink = link.appendingPathComponent("sub")

    XCTAssertTrue(FSIdentity.isDescendant(inside, of: real))
    XCTAssertTrue(FSIdentity.isDescendant(try sandbox.dir("deeper", in: inside), of: real))
    if try sandbox.isCaseInsensitive() {
      let upper = sandbox.root.appendingPathComponent("REAL", isDirectory: true)
      XCTAssertTrue(
        FSIdentity.isDescendant(inside, of: upper), "case-only prefix variant still matches")
    }
    XCTAssertTrue(FSIdentity.isDescendant(throughLink, of: real), "/link/sub is /real/sub")
    XCTAssertTrue(FSIdentity.isDescendant(link, of: real), "/link is /real")
    XCTAssertTrue(
      FSIdentity.isDescendant(real, of: real), "an item is its own descendant for the guard")
    XCTAssertFalse(FSIdentity.isDescendant(real, of: inside))
    XCTAssertFalse(
      FSIdentity.isDescendant(try sandbox.dir("realm"), of: real),
      "prefix of the name is not containment")
    XCTAssertFalse(
      FSIdentity.isDescendant(sandbox.root, of: link),
      "moving the link itself is not moving its target")
    XCTAssertTrue(FSIdentity.path("/Volumes/share/a", isInside: "/Volumes/share"))
    XCTAssertFalse(FSIdentity.path("/Volumes/shared", isInside: "/Volumes/share"))
    XCTAssertTrue(FSIdentity.path("/anything", isInside: "/"))
  }

  func testANegativeDeviceNumberIsItsBitsNotATrap() {
    XCTAssertEqual(FSIdentity.Fingerprint.deviceNumber(-1), 0xFFFF_FFFF)
    XCTAssertEqual(FSIdentity.Fingerprint.deviceNumber(16_777_220), 16_777_220)
  }
}

final class DropPreflightTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testPlanSeparatesTransfersNoOpsAndRejections() throws {
    let source = try sandbox.dir("src")
    let file = try sandbox.file("a.txt", in: source)
    let target = try sandbox.dir("dst")
    let missing = source.appendingPathComponent("gone.txt")

    guard
      case .transfer(let sources, let sameVolume) = DropPreflight.plan(
        [file, missing], into: target)
    else {
      return XCTFail("a real file dropped elsewhere transfers")
    }
    XCTAssertEqual(sources, [file.standardizedFileURL], "vanished items are skipped silently")
    XCTAssertTrue(sameVolume)
    XCTAssertEqual(
      DropPreflight.plan([file], into: source), .alreadyThere,
      "dropping where it already is does nothing")
    XCTAssertEqual(DropPreflight.plan([source], into: source), .rejected, "a folder into itself")
    XCTAssertEqual(
      DropPreflight.plan([source], into: try sandbox.dir("deep", in: source)), .rejected,
      "a folder into its descendant")
    XCTAssertEqual(DropPreflight.plan([missing], into: target), .rejected)
  }

  /// A copy asked for by its key: the item's own folder is a place like any other.
  func testDuplicatingKeepsTheItemsThatAreAlreadyThere() throws {
    let source = try sandbox.dir("src")
    let file = try sandbox.file("a.txt", in: source)
    let other = try sandbox.file("b.txt")
    XCTAssertEqual(
      DropPreflight.plan([file, other], into: source, duplicating: true),
      .transfer(sources: [file, other].map(\.standardizedFileURL), sameVolume: true))
    XCTAssertEqual(
      DropPreflight.plan([source], into: source, duplicating: true), .rejected,
      "a folder still does not go into itself")
  }

  /// A folder dropped beside other items into its own descendant stays in
  /// the list, so the plan names it as rejected instead of losing it silently.
  func testAnAncestorOfTheTargetStaysInTheListBesideOtherItems() throws {
    let source = try sandbox.dir("src")
    let deep = try sandbox.dir("deep", in: source)
    let other = try sandbox.file("o.txt", bytes: 1)
    guard case .transfer(let sources, _) = DropPreflight.plan([source, other], into: deep) else {
      return XCTFail("the file can go, so the drop is a transfer")
    }
    XCTAssertEqual(sources, [source, other].map(\.standardizedFileURL))
    let plan = ConflictScanner().scan(kind: .move, sources: sources, destination: deep)
    XCTAssertEqual(plan.rejected.map(\.source), [source.standardizedFileURL])
    XCTAssertEqual(plan.steps.map(\.source), [other.standardizedFileURL])
  }

  func testOutermostKeepsEachItemOnceAndDropsItemsInsideOthers() throws {
    let folder = try sandbox.dir("f")
    let inner = try sandbox.file("x", in: folder)
    let twin = try sandbox.file("y")
    XCTAssertEqual(
      FSIdentity.outermost([inner, twin, folder, twin, folder.appendingPathComponent("x")]),
      [twin, folder])
    XCTAssertEqual(FSIdentity.outermost([]), [])
    let named = ["/a", "/a/b", "/c", "/a", "/ab", "/c/d/e"].map { URL(fileURLWithPath: $0) }
    XCTAssertEqual(
      FSIdentity.outermost(named).map(\.path), ["/a", "/c", "/ab"],
      "a name that only starts like another is not inside it")
    XCTAssertEqual(FSIdentity.ancestors(of: "/a/b/c"), ["/a/b", "/a", "/"])
  }

  /// The temporary folder has two spellings, with and without "/private". A
  /// broken link inside a chosen folder still counts as inside it: named
  /// with "/private", the folder loses the prefix when standardized and the
  /// link, which leads nowhere, used to keep it.
  func testOutermostDropsABrokenLinkInsideAChosenFolder() throws {
    let root = sandbox.root.standardizedFileURL.path
    guard root.hasPrefix("/var/") || root.hasPrefix("/tmp/") else {
      throw XCTSkip("the temporary folder is not under /private here")
    }
    let folder = try sandbox.dir("f")
    let broken = folder.appendingPathComponent("broken")
    try FileManager.default.createSymbolicLink(
      at: broken, withDestinationURL: sandbox.root.appendingPathComponent("missing"))
    let spelled = [broken, folder].map { URL(fileURLWithPath: "/private" + $0.path) }
    XCTAssertEqual(FSIdentity.outermost(spelled).map(\.lastPathComponent), ["f"])
    XCTAssertEqual(FSIdentity.outermost(spelled.reversed()).map(\.lastPathComponent), ["f"])
  }

  func testTheSameFileThroughALinkedFolderIsAlreadyThere() throws {
    let real = try sandbox.dir("real")
    try sandbox.file("f.txt", bytes: 1, in: real)
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    XCTAssertEqual(
      DropPreflight.plan([link.appendingPathComponent("f.txt")], into: real), .alreadyThere)
  }
}
