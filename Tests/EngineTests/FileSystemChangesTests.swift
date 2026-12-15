import XCTest

final class FileSystemChangesTests: XCTestCase {
  func testReportedPathsMapToEverySpellingAPaneMayShow() {
    XCTAssertEqual(
      FileSystemChanges.aliases(of: "/private/var/folders/x/T/a/"),
      ["/private/var/folders/x/T/a", "/var/folders/x/T/a"])
    XCTAssertEqual(FileSystemChanges.aliases(of: "/private/tmp"), ["/private/tmp", "/tmp"])
    XCTAssertEqual(
      FileSystemChanges.aliases(of: "/System/Volumes/Data/Users/me/Docs/"),
      ["/System/Volumes/Data/Users/me/Docs", "/Users/me/Docs"])
    XCTAssertEqual(FileSystemChanges.aliases(of: "/Users/me/"), ["/Users/me"])
    XCTAssertEqual(FileSystemChanges.aliases(of: "/"), ["/"])
    XCTAssertEqual(
      FileSystemChanges.aliases(of: "/private/variable"), ["/private/variable"],
      "only whole components are mapped")
  }

  func testHistoryIsReplayedOnlyFromTheSameEventDatabase() {
    XCTAssertEqual(
      FileSystemChanges.startPoint(storedEventID: "500", storedVolume: "A", currentVolume: "A"),
      .resume(from: 500))
    XCTAssertEqual(
      FileSystemChanges.startPoint(storedEventID: "500", storedVolume: "A", currentVolume: "B"),
      .forgetEverything,
      "another boot volume or a reset event database: stored sizes cannot be trusted")
    XCTAssertEqual(
      FileSystemChanges.startPoint(storedEventID: nil, storedVolume: "A", currentVolume: "A"),
      .forgetEverything)
    XCTAssertEqual(
      FileSystemChanges.startPoint(storedEventID: "zero", storedVolume: "A", currentVolume: "A"),
      .forgetEverything)
    XCTAssertEqual(
      FileSystemChanges.startPoint(storedEventID: "0", storedVolume: "A", currentVolume: "A"),
      .forgetEverything)
    XCTAssertEqual(
      FileSystemChanges.startPoint(storedEventID: "7", storedVolume: "A", currentVolume: nil),
      .forgetEverything)
  }
}
