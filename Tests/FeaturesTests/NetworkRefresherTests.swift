import XCTest

/// The shared watch of network folders: one watch per folder, cheap checks, events, lost folders, hidden
/// windows. The policy, the open and the folder date are injected: no share
/// is needed, and the sandbox's own kqueue stands in for the server's.
@MainActor
final class NetworkRefresherTests: XCTestCase {
  var sandbox: URL!
  /// Fast enough for a test, slow enough not to busy-loop.
  static let check: Duration = .milliseconds(40)

  override func setUpWithError() throws {
    sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(
      "NetworkRefresher-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: sandbox) }

  /// A pane stand-in that counts what reached it.
  final class Subscriber: NetworkRefreshSubscriber {
    var wantsNetworkChecks = true
    var isNetworkFocused = false
    private(set) var changes = 0
    private(set) var losses = 0
    private(set) var refreshes = 0
    func networkFolderChanged() { changes += 1 }
    func networkFolderLost() { losses += 1 }
    /// False stands for a pane in the middle of an operation.
    var canList = true
    func refreshFromNetworkCheck() async -> Bool {
      if canList { refreshes += 1 }
      return canList
    }
  }

  /// The folder stamp the checks see; tests move it.
  final class Stamp: @unchecked Sendable {
    private let lock = NSLock()
    private var stamp: String? = "1000"
    private var reads = 0
    func set(_ stamp: String?) {
      lock.lock()
      self.stamp = stamp
      lock.unlock()
    }
    func read() -> String? {
      lock.lock()
      defer { lock.unlock() }
      reads += 1
      return stamp
    }
    var count: Int {
      lock.lock()
      defer { lock.unlock() }
      return reads
    }
  }

  /// Checks every `check` (focused) or twice that (unfocused), safety check 25× that.
  static let timing = NetworkCheckTiming(focused: check, unfocused: check * 2, safety: check * 25)

  private func refresher(
    notify: Bool, stamp: Stamp, fullListingAfter: Duration = .seconds(600),
    open: @escaping @Sendable (String) async -> Int32? = { Darwin.open($0, O_EVTONLY) }
  ) -> NetworkRefresher {
    var hooks = NetworkRefresher.Hooks()
    hooks.policy = { _ in
      NetworkWatchPolicy(usesNotifications: notify, fullListingAfter: fullListingAfter)
    }
    hooks.openWatch = open
    hooks.folderStamp = { _ in stamp.read() }
    hooks.timing = Self.timing
    return NetworkRefresher(hooks: hooks)
  }

  /// A change seen while the pane could not list must not be ticked off.
  func testAChangeSeenDuringAnOperationIsListedAfterIt() async throws {
    let stamp = Stamp()
    let refresher = refresher(notify: false, stamp: stamp)
    let pane = Subscriber()
    refresher.subscribe(pane, to: sandbox)
    let first = await waitUntil { pane.refreshes == 1 }
    XCTAssertTrue(first, "the first check lists")
    pane.canList = false
    stamp.set("2000")
    let reads = stamp.count
    let checked = await waitUntil { stamp.count > reads + 2 }
    XCTAssertTrue(checked)
    XCTAssertEqual(pane.refreshes, 1)
    pane.canList = true
    let listed = await waitUntil { pane.refreshes == 2 }
    XCTAssertTrue(listed, "the change is still new once the operation is over")
    let after = stamp.count
    _ = await waitUntil { stamp.count > after + 2 }
    XCTAssertEqual(pane.refreshes, 2, "and is listed once")
    refresher.unsubscribe(pane)
  }

  func testTwoPanesShareOneWatchAndTheLastOneTakesItDown() async throws {
    let folder = sandbox.appendingPathComponent("shared", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let refresher = refresher(notify: true, stamp: Stamp())
    let first = Subscriber()
    let second = Subscriber()
    refresher.subscribe(first, to: folder)
    refresher.subscribe(second, to: folder)
    refresher.subscribe(second, to: folder)
    XCTAssertEqual(refresher.watchedFolderCount, 1)
    XCTAssertEqual(refresher.subscriberCount(for: folder), 2)
    let watching = await waitUntil { refresher.notificationWatchCount == 1 }
    XCTAssertTrue(watching, "one kqueue watch for both panes")
    refresher.unsubscribe(first)
    XCTAssertEqual(refresher.watchedFolderCount, 1, "the other pane still shows it")
    refresher.unsubscribe(second)
    XCTAssertEqual(refresher.watchedFolderCount, 0)
    XCTAssertEqual(refresher.notificationWatchCount, 0)
    let other = sandbox.appendingPathComponent("other", isDirectory: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    refresher.subscribe(first, to: folder)
    refresher.subscribe(first, to: other)
    XCTAssertEqual(
      refresher.subscriberCount(for: folder), 0, "moving to another folder leaves the first")
    XCTAssertEqual(refresher.subscriberCount(for: other), 1)
    refresher.unsubscribe(first)
  }

  func testAnEventReachesEveryPaneAndALostFolderIsReported() async throws {
    let folder = sandbox.appendingPathComponent("events", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let refresher = refresher(notify: true, stamp: Stamp())
    let first = Subscriber()
    let second = Subscriber()
    refresher.subscribe(first, to: folder)
    refresher.subscribe(second, to: folder)
    _ = await waitUntil { refresher.notificationWatchCount == 1 }
    let delivered = try await armWatch(in: folder) { first.changes > 0 && second.changes > 0 }
    XCTAssertTrue(delivered)
    second.wantsNetworkChecks = false
    let before = second.changes
    let firstBefore = first.changes
    try Data().write(to: folder.appendingPathComponent("another.txt"))
    let woken = await waitUntil { first.changes > firstBefore }
    XCTAssertTrue(woken)
    XCTAssertEqual(second.changes, before, "a hidden pane is not woken by events")
    try FileManager.default.moveItem(at: folder, to: sandbox.appendingPathComponent("renamed"))
    let lost = await waitUntil { first.losses == 1 && second.losses == 1 }
    XCTAssertTrue(lost, "every pane learns the folder is gone")
    XCTAssertEqual(
      refresher.notificationWatchCount, 0, "the dead descriptor is dropped; checks continue")
    refresher.unsubscribe(first)
    refresher.unsubscribe(second)
  }

  func testChecksListOnlyWhenTheDateMovesOrAFullListingIsDue() async throws {
    let stamp = Stamp()
    let refresher = refresher(notify: false, stamp: stamp)
    let pane = Subscriber()
    refresher.subscribe(pane, to: sandbox)
    let first = await waitUntil { pane.refreshes == 1 }
    XCTAssertTrue(first, "the first check has nothing to compare with")
    let reads = stamp.count
    _ = await waitUntil { stamp.count >= reads + 3 }
    XCTAssertEqual(pane.refreshes, 1, "three checks, same date: no listing")
    stamp.set("2000")
    let moved = await waitUntil { pane.refreshes == 2 }
    XCTAssertTrue(moved)
    refresher.unsubscribe(pane)

    let every = Stamp()
    let periodic = self.refresher(notify: false, stamp: every, fullListingAfter: Self.check * 3)
    let other = Subscriber()
    periodic.subscribe(other, to: sandbox)
    let full = await waitUntil { other.refreshes >= 2 }
    XCTAssertTrue(full, "a full listing comes once its time has passed, though the stamp stays")
    periodic.unsubscribe(other)
  }

  func testTheFocusedFolderIsCheckedOftenAndFocusTakesEffectAtOnce() async throws {
    let stamp = Stamp()
    var hooks = NetworkRefresher.Hooks()
    hooks.policy = { _ in
      NetworkWatchPolicy(usesNotifications: false, fullListingAfter: .seconds(600))
    }
    hooks.folderStamp = { _ in stamp.read() }
    hooks.timing = NetworkCheckTiming(
      focused: Self.check, unfocused: .seconds(60), safety: .seconds(60))
    let refresher = NetworkRefresher(hooks: hooks)
    let pane = Subscriber()
    refresher.subscribe(pane, to: sandbox)
    try await Task.sleep(for: Self.check * 4)
    XCTAssertEqual(stamp.count, 0, "unfocused: the long interval has not passed")
    pane.isNetworkFocused = true
    refresher.attentionChanged()
    let checked = await waitUntil { stamp.count >= 3 }
    XCTAssertTrue(checked, "focused: checked every short interval, starting at once")
    refresher.unsubscribe(pane)
  }

  func testAServerFolderUsesItsOwnStampAndWithoutOneIsNotSpedUp() async throws {
    let refresher = refresher(notify: false, stamp: Stamp())
    let server = try XCTUnwrap(URL(string: "davs://cloud.example.com/dav/"))
    let pane = Subscriber()
    pane.isNetworkFocused = true
    let calls = Stamp()
    refresher.subscribe(pane, to: server) { _ in calls.read() }
    let stamped = await waitUntil { calls.count >= 2 && pane.refreshes == 1 }
    XCTAssertTrue(stamped, "the provider's stamp, not a stat")
    XCTAssertEqual(refresher.subscriberCount(for: server), 1)
    refresher.unsubscribe(pane)

    let unstamped = Subscriber()
    unstamped.isNetworkFocused = true
    let none = Stamp()
    none.set(nil)
    refresher.subscribe(unstamped, to: server) { _ in none.read() }
    _ = await waitUntil { none.count >= 1 }
    try await Task.sleep(for: Self.check * 3)
    XCTAssertLessThanOrEqual(
      none.count, 3, "no cheap stamp: checked at the unfocused interval (each check is a listing)")
    XCTAssertEqual(unstamped.refreshes, none.count, "every check without a stamp lists")
    refresher.unsubscribe(unstamped)
  }

  func testHiddenPanesAreNotCheckedAndAHungOpenFallsBackToChecks() async throws {
    let stamp = Stamp()
    let refresher = refresher(notify: true, stamp: stamp) { _ in
      try? await Task.sleep(for: .seconds(30))  // a server that never answers
      return nil
    }
    let pane = Subscriber()
    pane.wantsNetworkChecks = false
    refresher.subscribe(pane, to: sandbox)
    try await Task.sleep(for: Self.check * 4)
    XCTAssertEqual(stamp.count, 0, "nobody looks: no stat goes to the server")
    XCTAssertEqual(pane.refreshes, 0)
    XCTAssertEqual(refresher.notificationWatchCount, 0)
    pane.wantsNetworkChecks = true
    let checked = await waitUntil { pane.refreshes == 1 }
    XCTAssertTrue(checked, "without a watch the folder is checked like a poll")
    refresher.unsubscribe(pane)
    XCTAssertEqual(refresher.watchedFolderCount, 0)
  }

  func testAHiddenWindowStopsChecksForItsPanes() async throws {
    let harness = try PaneHarness()
    defer { harness.tearDown() }
    let window = WindowState(startURL: harness.root) { [harness] url in harness.makePane(at: url) }
    defer { for tab in window.tabs { tab.retire() } }
    let pane = window.activePane
    XCTAssertTrue(pane.wantsNetworkChecks)
    window.setOccluded(true)
    XCTAssertFalse(pane.isOnScreen)
    XCTAssertFalse(pane.wantsNetworkChecks, "a hidden, minimized or covered window is not checked")
    window.setOccluded(false)
    XCTAssertTrue(pane.wantsNetworkChecks)
  }

  func testAPaneOnALocalFolderNeverSubscribes() async throws {
    let harness = try PaneHarness()
    defer { harness.tearDown() }
    let refresher = refresher(notify: true, stamp: Stamp())
    let pane = harness.makePane(at: harness.root)
    pane.networkRefresher = refresher
    await pane.reloadAndWait()
    XCTAssertFalse(pane.isNetworkVolume)
    XCTAssertEqual(refresher.watchedFolderCount, 0)
    XCTAssertTrue(pane.wantsNetworkChecks)
    pane.retire()
  }

  /// The folder may be left while its watch descriptor is still being opened;
  /// the descriptor that then arrives is closed, not leaked.
  func testADescriptorOpenedAfterTheFolderWasLeftIsClosed() async throws {
    let folder = sandbox.appendingPathComponent("late", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let gate = TestGate()
    let late = try ObservedDescriptor()
    // Suspends until released — not a sleep loop: the hook runs on the main
    // actor and a cancelled task's sleep returns at once, which would spin.
    let refresher = refresher(notify: true, stamp: Stamp()) { _ in
      await gate.wait()
      return late.descriptor
    }
    let pane = Subscriber()
    refresher.subscribe(pane, to: folder)
    refresher.unsubscribe(pane)  // gone before the open finishes
    XCTAssertEqual(refresher.watchedFolderCount, 0)
    XCTAssertFalse(late.isClosed)
    gate.release()
    let closed = await waitUntil { late.isClosed }
    XCTAssertTrue(closed, "the late descriptor was closed")
  }
}
