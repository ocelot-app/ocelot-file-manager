import XCTest

/// The synchronous wait AppleScript answers through: a result, an error, or
/// the deadline, never longer.
final class BoundedWaitTests: XCTestCase {
  func testTheResultComesBack() throws {
    XCTAssertEqual(try BoundedWait.run(timeout: .seconds(2)) { 41 + 1 }, 42)
  }

  func testTheWorksErrorComesBack() {
    struct Boom: Error {}
    XCTAssertThrowsError(try BoundedWait.run(timeout: .seconds(2)) { throw Boom() }) { error in
      XCTAssertTrue(error is Boom)
    }
  }

  /// A hung probe (a dead share) gives up at the deadline; it finishes later, unheard.
  func testAHungCallTimesOutAtTheDeadline() {
    let started = ContinuousClock.now
    XCTAssertThrowsError(
      try BoundedWait.run(timeout: .milliseconds(100), path: "/Volumes/Dead") {
        Thread.sleep(forTimeInterval: 2)
        return 1
      }
    ) { error in
      XCTAssertEqual(error as? FileSystemError, .timedOut(path: "/Volumes/Dead"))
    }
    XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
  }
}
