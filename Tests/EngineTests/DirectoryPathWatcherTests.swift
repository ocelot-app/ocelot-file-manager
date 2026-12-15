import XCTest

final class DirectoryPathWatcherTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// A dispatch source starts delivering a moment after it is made. Files are
  /// added to the watched folder until the watcher reports one: no fixed
  /// pause decides the test.
  private func arm(_ armed: LockedList<Bool>, in dir: URL) async throws {
    for index in 0..<500 where armed.items.isEmpty {
      try sandbox.file("arming-\(index)", in: dir)
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(armed.items.isEmpty, "the watcher never reported a change")
  }

  func testAncestorRenameIsReportedAsLocationChange() async throws {
    let grand = try sandbox.dir("grand")
    let parent = try sandbox.dir("parent", in: grand)
    let leaf = try sandbox.dir("leaf", in: parent)
    let located = expectation(description: "ancestor location")
    located.assertForOverFulfill = false
    let armed = LockedList<Bool>()
    let watcher = try XCTUnwrap(
      DirectoryPathWatcher(url: leaf) { change in
        if change == .contents { armed.append(true) }
        if change == .location(ancestor: true) { located.fulfill() }
      })
    XCTAssertGreaterThanOrEqual(
      watcher.descriptorCount, 3, "leaf + parent + grand (+ sandbox ancestors)")
    try await arm(armed, in: leaf)
    try FileManager.default.moveItem(
      at: grand, to: sandbox.root.appendingPathComponent("grand-renamed"))
    await fulfillment(of: [located], timeout: 10)
    watcher.cancel()
  }

  func testOwnContentsAndOwnRenameAreDistinguished() async throws {
    let dir = try sandbox.dir("own")
    let contents = expectation(description: "contents")
    contents.assertForOverFulfill = false
    let moved = expectation(description: "own location")
    moved.assertForOverFulfill = false
    let armed = LockedList<Bool>()
    let watcher = try XCTUnwrap(
      DirectoryPathWatcher(url: dir) { change in
        switch change {
        case .contents:
          armed.append(true)
          contents.fulfill()
        case .location(ancestor: false): moved.fulfill()
        case .location(ancestor: true): break
        }
      })
    try await arm(armed, in: dir)
    await fulfillment(of: [contents], timeout: 10)
    try FileManager.default.moveItem(at: dir, to: sandbox.root.appendingPathComponent("own-moved"))
    await fulfillment(of: [moved], timeout: 10)
    watcher.cancel()
  }
}
