import XCTest

final class HostAPIVersionTests: XCTestCase {
  func testHostAPIRanges() {
    XCTAssertEqual(HostAPIVersion.current.description, "0.9")
    XCTAssertTrue(
      HostAPIVersion.range(.init(min: "0.9", max: "1"), contains: .current),
      "the range every manifest declares: this host and every 1.x")
    XCTAssertTrue(HostAPIVersion.range(.init(min: "0.9", max: "0"), contains: .current))
    XCTAssertTrue(
      HostAPIVersion.range(.init(min: "0", max: "0"), contains: .current), "a bare major is any 0.x"
    )
    XCTAssertTrue(HostAPIVersion.range(.init(min: "0.1", max: "0.9"), contains: .current))
    XCTAssertFalse(
      HostAPIVersion.range(.init(min: "0.1", max: "0.8"), contains: .current),
      "an exact max is inclusive of that minor only")
    XCTAssertFalse(
      HostAPIVersion.range(.init(min: "0.10", max: "0"), contains: .current),
      "a plugin that needs a later minor waits for it")
    XCTAssertFalse(
      HostAPIVersion.range(.init(min: "1.0", max: "1"), contains: .current),
      "1.x is a later major: not this host")
    XCTAssertFalse(HostAPIVersion.range(.init(min: "x", max: "0"), contains: .current))
  }

  func testAVersionIsMajorOrMajorMinorAndNothingElse() {
    for bad in ["", "1.", ".1", "1.0.7", "a.b", " 1", "1 ", "1.x", "1..0"] {
      XCTAssertNil(HostAPIVersion(bad), "'\(bad)' must be rejected, not truncated")
    }
    XCTAssertEqual(HostAPIVersion("1")?.description, "1.0")
    XCTAssertEqual(HostAPIVersion("01.2")?.description, "1.2")
  }
}
