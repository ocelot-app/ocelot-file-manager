import XCTest

/// Load tests: speed at volume. Not part of `make test` (they compete for the
/// disk with everything running in parallel); `make test-highload` runs them.
@MainActor
final class PaneLoadTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Select All in a big folder and asking for the selection stay cheap:
  /// menus ask dozens of times per update.
  func testSelectingEverythingInABigFolderStaysCheap() async throws {
    let big = try harness.dir("big")
    for index in 0..<5_000 { try harness.file("f\(index).txt", in: big, bytes: 0) }
    let pane = await harness.pane(at: big)
    XCTAssertEqual(pane.items.count, 5_000)
    pane.selectAll()
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for _ in 0..<20 { XCTAssertEqual(pane.selectedItems.count, 5_000) }
    }
    XCTAssertLessThan(elapsed, .seconds(2), "twenty reads of a 5 000-item selection")
  }
}
