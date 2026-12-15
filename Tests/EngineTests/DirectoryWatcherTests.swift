import XCTest

final class DirectoryWatcherTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// A dispatch source starts delivering a moment after it is made. Files are
  /// added until the watcher reports one: no fixed pause decides the test.
  private func arm(_ events: LockedList<DirectoryWatcher.Event>, in dir: URL) async throws {
    for index in 0..<500 where events.items.isEmpty {
      try sandbox.file("arming-\(index)", in: dir)
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(events.items.isEmpty, "the watcher never reported a change")
    // Events of the arming files still on their way land before the test goes on.
    try await Task.sleep(for: .milliseconds(100))
  }

  func testFiresOnCreateDeleteAndRenameInside() async throws {
    let dir = try sandbox.dir("watched")
    let events = LockedList<DirectoryWatcher.Event>()
    let watcher = try XCTUnwrap(
      DirectoryWatcher(url: dir) { event in
        if event.contains(.write) { events.append(event) }
      })
    defer { watcher.cancel() }
    try await arm(events, in: dir)
    let file = dir.appendingPathComponent("a.txt")
    let renamed = dir.appendingPathComponent("b.txt")
    let changes: [(name: String, make: () throws -> Void)] = [
      ("create", { try self.sandbox.file("a.txt", in: dir) }),
      ("rename", { try FileManager.default.moveItem(at: file, to: renamed) }),
      ("delete", { try FileManager.default.removeItem(at: renamed) }),
    ]
    // Each change waits for its own event: a source merges changes that
    // arrive before its handler ran, so three changes at once may be one event.
    for change in changes {
      let seen = events.items.count
      try change.make()
      let fired = await waitUntil { events.items.count > seen }
      XCTAssertTrue(fired, change.name)
    }
  }

  func testFiresWhenTheDirectoryItselfIsRenamedOrDeleted() async throws {
    let dir = try sandbox.dir("doomed")
    let events = LockedList<DirectoryWatcher.Event>()
    let watcher = try XCTUnwrap(DirectoryWatcher(url: dir) { events.append($0) })
    defer { watcher.cancel() }
    try await arm(events, in: dir)
    try FileManager.default.moveItem(at: dir, to: sandbox.root.appendingPathComponent("renamed"))
    let gone = await waitUntil { events.items.contains { $0.affectsDirectoryItself } }
    XCTAssertTrue(gone)
  }

  func testMissingDirectoryYieldsNil() {
    XCTAssertNil(DirectoryWatcher(url: sandbox.root.appendingPathComponent("nope")) { _ in })
  }

  func testDescriptorsAreNotLeaked() async throws {
    let dir = try sandbox.dir("fd")
    @Sendable func probeFD() -> Int32 {
      let fd = open(dir.path, O_EVTONLY)
      close(fd)
      return fd
    }
    let before = probeFD()
    for _ in 0..<100 {
      var watcher = DirectoryWatcher(url: dir) { _ in }
      XCTAssertNotNil(watcher)
      watcher?.cancel()
      watcher = nil
    }
    // Cancel handlers close the descriptors a moment later, on the source's queue.
    let released = await waitUntil { probeFD() <= before + 4 }
    XCTAssertTrue(released, "fd numbers must not climb: \(before) → \(probeFD())")
  }
}
