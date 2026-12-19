import Observation
import XCTest

@MainActor
@Observable
final class DerivedValueSource {
  var count = 0
}

@MainActor
final class DerivedValueTests: XCTestCase {
  private typealias Source = DerivedValueSource

  func testTheValueFollowsTheSource() async {
    let source = Source()
    let doubled = DerivedValue(source) { $0.count * 2 }
    XCTAssertEqual(doubled.value, 0)
    source.count = 2
    let followed = await waitUntil { doubled.value == 4 }
    XCTAssertTrue(followed)
    source.count = 3
    let again = await waitUntil { doubled.value == 6 }
    XCTAssertTrue(again, "watched again after each change")
  }

  /// The point of the type: a reader is told only when the result differs.
  func testAnEqualResultTellsNoReader() async throws {
    let source = Source()
    source.count = 1
    let positive = DerivedValue(source) { $0.count > 0 }
    let told = Flag(false)
    withObservationTracking {
      _ = positive.value
    } onChange: {
      told.value = true
    }
    source.count = 2
    // Proves that nothing happens: the value is re-read on the next turns.
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertFalse(told.value, "still positive")
    source.count = 0
    let changed = await waitUntil { told.value }
    XCTAssertTrue(changed)
    XCTAssertFalse(positive.value)
  }

  func testRefreshReadsAtOnce() {
    let source = Source()
    let doubled = DerivedValue(source) { $0.count * 2 }
    source.count = 5
    doubled.refresh()
    XCTAssertEqual(doubled.value, 10, "a writer sees its own change before the next turn")
  }

  func testAGoneSourceKeepsTheLastValue() async throws {
    var source: Source? = Source()
    source?.count = 1
    let doubled = DerivedValue(try XCTUnwrap(source)) { $0.count * 2 }
    source = nil
    doubled.refresh()
    XCTAssertEqual(doubled.value, 2)
  }

  func testOneValuePerKey() {
    let source = Source()
    let values = DerivedValues<Source>()
    let first = values.value("a", of: source) { $0.count }
    let again = values.value("a", of: source) { $0.count + 100 }
    XCTAssertTrue(first === again, "the first request decides how the value is computed")
    XCTAssertEqual(again.value, 0)
  }
}
