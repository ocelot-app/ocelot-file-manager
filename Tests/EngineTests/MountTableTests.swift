import XCTest

final class MountTableTests: XCTestCase {
  func testPrefixMatchingIsComponentWise() {
    let table = MountTable(networkMountPoints: [
      "/Volumes/share", "/Volumes/share/nested", "/Volumes/other/",
    ])
    XCTAssertTrue(table.isNetwork(URL(fileURLWithPath: "/Volumes/share")))
    XCTAssertTrue(table.isNetwork(URL(fileURLWithPath: "/Volumes/share/a/b/c")))
    XCTAssertTrue(table.isNetwork(URL(fileURLWithPath: "/Volumes/other/x")))
    XCTAssertFalse(
      table.isNetwork(URL(fileURLWithPath: "/Volumes/shared/file")),
      "no match across a component boundary")
    XCTAssertFalse(table.isNetwork(URL(fileURLWithPath: "/Volumes")))
    XCTAssertFalse(table.isNetwork(URL(fileURLWithPath: "/Users/someone/Documents")))
    XCTAssertEqual(
      table.networkMountPoint(for: URL(fileURLWithPath: "/Volumes/share/nested/deep")),
      "/Volumes/share/nested", "the deepest mount wins")
    XCTAssertEqual(
      table.networkMountPoint(for: URL(fileURLWithPath: "/Volumes/share/x")), "/Volumes/share")
  }

  func testEmptyTableIsAllLocal() {
    let table = MountTable(networkMountPoints: [])
    XCTAssertFalse(table.isNetwork(URL(fileURLWithPath: "/")))
    XCTAssertFalse(table.isNetwork(URL(fileURLWithPath: "/Volumes/anything")))
  }

  func testLiveTableNeverMarksTheBootVolumeAsNetwork() {
    let live = MountTable.current()
    XCTAssertFalse(live.isNetwork(URL(fileURLWithPath: "/")))
    XCTAssertFalse(live.isNetwork(FileManager.default.temporaryDirectory))
    XCTAssertFalse(MountTable.shared.isNetwork(URL(fileURLWithPath: "/usr/bin")))
    MountTable.shared.refresh()
    XCTAssertEqual(MountTable.shared.snapshot, live)
  }
}
