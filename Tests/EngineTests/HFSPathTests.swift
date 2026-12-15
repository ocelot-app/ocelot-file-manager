import XCTest

/// AppleScript's colon paths ("as text").
final class HFSPathTests: XCTestCase {
  private func hfs(_ path: String, folder: Bool = false) -> String {
    HFSPath.string(for: URL(fileURLWithPath: path), isFolder: folder, startupDiskName: "Mac")
  }

  func testPathsOnTheStartupDiskStartWithItsName() {
    XCTAssertEqual(hfs("/Users/me/report.pdf"), "Mac:Users:me:report.pdf")
    XCTAssertEqual(hfs("/Users/me", folder: true), "Mac:Users:me:")
    XCTAssertEqual(hfs("/", folder: true), "Mac:")
  }

  func testPathsOnOtherVolumesStartWithTheVolume() {
    XCTAssertEqual(hfs("/Volumes/Backup/Photos", folder: true), "Backup:Photos:")
    XCTAssertEqual(hfs("/Volumes/Backup", folder: true), "Backup:")
    XCTAssertEqual(hfs("/Volumes/Backup/a.txt"), "Backup:a.txt")
  }

  func testAColonInANameIsASlash() {
    XCTAssertEqual(hfs("/tmp/odd:name.txt"), "Mac:tmp:odd/name.txt")
  }

  func testVolumeRoots() {
    XCTAssertTrue(HFSPath.isVolumeRoot("/"))
    XCTAssertTrue(HFSPath.isVolumeRoot("/Volumes/Backup"))
    XCTAssertTrue(HFSPath.isVolumeRoot("/Volumes/Backup/"))
    XCTAssertFalse(HFSPath.isVolumeRoot("/Volumes"))
    XCTAssertFalse(HFSPath.isVolumeRoot("/Volumes/"))
    XCTAssertFalse(HFSPath.isVolumeRoot("/Volumes/Backup/Photos"))
    XCTAssertFalse(HFSPath.isVolumeRoot("/Users"))
  }
}
