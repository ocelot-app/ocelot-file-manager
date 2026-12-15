import XCTest

final class AppVersionTests: XCTestCase {
  func testNumbersCompareAsNumbersNotAsText() throws {
    let older = try XCTUnwrap(AppVersion("0.9"))
    let newer = try XCTUnwrap(AppVersion("0.10"))
    XCTAssertLessThan(older, newer)
    XCTAssertLessThan(try XCTUnwrap(AppVersion("0.9")), try XCTUnwrap(AppVersion("0.9.1")))
    XCTAssertLessThan(try XCTUnwrap(AppVersion("0.9.9")), try XCTUnwrap(AppVersion("1")))
    XCTAssertGreaterThan(try XCTUnwrap(AppVersion("2.0.0.1")), try XCTUnwrap(AppVersion("2")))
  }

  func testTrailingZerosDoNotMakeAVersionNewer() throws {
    let short = try XCTUnwrap(AppVersion("1.0"))
    let long = try XCTUnwrap(AppVersion("1.0.0"))
    XCTAssertEqual(short, long)
    XCTAssertFalse(short < long)
    XCTAssertFalse(long < short)
    XCTAssertEqual(short.description, "1.0", "shown as it was written")
  }

  func testTextThatIsNotAVersionIsRefused() {
    let hostile = [
      "", ".", "1.", ".1", "1..2", "1.a", "-1", "+1", " 1.0", "1.0 ", "1,0", "v1.0", "1.2.3.4.5",
      "1234567", "１.０", "1.0-beta", "0x10", "1e3",
    ]
    for text in hostile {
      XCTAssertNil(AppVersion(text), "\"\(text)\" was read as a version")
    }
  }

  func testTheSystemVersionReadsAsAVersion() throws {
    let system = AppVersion(
      OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0))
    XCTAssertEqual(system.description, "15.2.0")
    XCTAssertEqual(system, try XCTUnwrap(AppVersion("15.2")))
    XCTAssertGreaterThan(system, try XCTUnwrap(AppVersion("14.4")))
  }
}
