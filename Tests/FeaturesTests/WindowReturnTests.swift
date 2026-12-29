import XCTest

/// SwiftUI closes a window and opens it again with the same state when
/// another app hands over a file: such a window must go on working, and one
/// that closed for good must stop.
@MainActor
final class WindowReturnTests: XCTestCase {
  private static let grace: Duration = .milliseconds(100)
  private var harness: PaneHarness!
  private var session: SessionCoordinator!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    session = SessionCoordinator(persistence: try harness.makePersistence())
  }

  override func tearDown() {
    harness.tearDown()
  }

  private func makeWindow() -> (WindowState, SidebarModel) {
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    let sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    window.sidebar = sidebar
    session.register(window)
    return (window, sidebar)
  }

  /// Whether a disk connected now would show: the list, emptied here, is read again.
  private func hearsOfDisks(_ sidebar: SidebarModel, within timeout: Duration) async -> Bool {
    sidebar.volumeEntries = []
    NotificationCenter.default.post(name: AppLifecycle.volumesDidChange, object: nil)
    return await waitUntil(timeout) { !sidebar.volumeEntries.isEmpty }
  }

  func testAWindowShownAgainGoesOnWorking() async {
    let (window, sidebar) = makeWindow()
    defer { window.retire() }
    let listed = await waitUntil { !sidebar.volumeEntries.isEmpty }
    XCTAssertTrue(listed)

    session.windowDisappeared(window, grace: Self.grace)
    XCTAssertTrue(session.orderedWindows.isEmpty)
    session.windowReappeared(window)
    session.windowReappeared(window)
    XCTAssertEqual(session.orderedWindows.count, 1, "listed once")

    try? await Task.sleep(for: Self.grace * 3)  // proves that nothing retires it later
    XCTAssertFalse(window.activePane.isRetired)
    let hears = await hearsOfDisks(sidebar, within: stateDeadline)
    XCTAssertTrue(hears, "a disk connected later must show in the sidebar")
  }

  func testAClosedWindowStopsItsWork() async {
    let (window, sidebar) = makeWindow()
    let listed = await waitUntil { !sidebar.volumeEntries.isEmpty }
    XCTAssertTrue(listed)

    session.windowDisappeared(window, grace: Self.grace)
    XCTAssertTrue(session.orderedWindows.isEmpty, "a closed window takes no more requests")
    let retired = await waitUntil { window.activePane.isRetired }
    XCTAssertTrue(retired)
    let hears = await hearsOfDisks(sidebar, within: .milliseconds(300))
    XCTAssertFalse(hears)
  }
}
