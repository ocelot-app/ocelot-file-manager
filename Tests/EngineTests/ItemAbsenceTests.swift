import XCTest

/// An item that is not there: deleted, on a disk that is away, or there and
/// unreadable. Each has its own text.
final class ItemAbsenceTests: XCTestCase {
  private var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testAnItemThatIsThereIsNotAbsent() throws {
    XCTAssertNil(ItemAbsence.of(try sandbox.file("a.txt")))
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: "/nowhere")
    XCTAssertNil(ItemAbsence.of(link), "a broken link is an item itself")
  }

  func testADeletedItemIsGoneAndAnUnpluggedDiskIsAway() {
    XCTAssertEqual(ItemAbsence.of(sandbox.root.appendingPathComponent("none")), .gone)
    let unplugged = URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/a.txt")
    XCTAssertEqual(ItemAbsence.of(unplugged), .diskAway)
  }

  func testAnItemBehindAClosedFolderIsNotCalledGone() throws {
    let folder = try sandbox.dir("closed")
    let file = try sandbox.file("a.txt", in: folder)
    chmod(folder.path, 0)
    defer { chmod(folder.path, 0o755) }
    XCTAssertEqual(ItemAbsence.of(file), .unreadable(code: EACCES))
  }

  /// A link to an unplugged disk is not broken: its original comes back.
  func testALinkToAnUnpluggedDiskIsNotConnected() throws {
    let link = sandbox.root.appendingPathComponent("link")
    let target = "/Volumes/\(UUID().uuidString)/a.txt"
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
    XCTAssertEqual(LinkResolver.resolveSymlink(at: link).target, .notConnected)
    let broken = sandbox.root.appendingPathComponent("broken")
    try FileManager.default.createSymbolicLink(
      atPath: broken.path, withDestinationPath: sandbox.root.path + "/none")
    XCTAssertEqual(LinkResolver.resolveSymlink(at: broken).target, .missing)
  }
}
