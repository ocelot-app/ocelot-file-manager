import XCTest

/// The sidebar's free-space bars: read again only when asked, a burst of
/// requests costs one read, and only the numbers change.
@MainActor
final class SidebarCapacityTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  final class ReadCount: @unchecked Sendable {
    /// Guards `value`: the reads run on a detached task, the test reads on the main actor.
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
  }

  private func sidebar(reads: ReadCount, available: Int64) async -> SidebarModel? {
    let sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    let listed = await waitUntil { !sidebar.volumeEntries.isEmpty }
    guard listed else { return nil }
    sidebar.capacityInterval = .milliseconds(300)
    sidebar.readCapacity = { volume in
      reads.add()
      return StandardLocations.Volume(
        url: volume.url, name: "renamed", isInternal: false, isNetwork: false,
        isRootFileSystem: false, totalCapacity: available * 2, availableCapacity: available)
    }
    return sidebar
  }

  func testABurstOfRequestsCostsOneReadAndOneDuringThePauseOneMore() async throws {
    let reads = ReadCount()
    let maybeSidebar = await sidebar(reads: reads, available: 42)
    let sidebar = try XCTUnwrap(maybeSidebar)
    defer { sidebar.retire() }
    let volumes = sidebar.volumeEntries.count
    let names = sidebar.volumeEntries.map(\.volume.name)
    for _ in 0..<5 { sidebar.refreshCapacities() }
    let updated = await waitUntil {
      sidebar.volumeEntries.allSatisfy { $0.volume.availableCapacity == 42 }
    }
    XCTAssertTrue(updated)
    XCTAssertEqual(sidebar.volumeEntries.map(\.volume.name), names, "only the numbers change")
    XCTAssertEqual(reads.value, volumes, "five requests, one read")

    sidebar.refreshCapacities()  // during the pause after the read
    sidebar.refreshCapacities()
    let again = await waitUntil { reads.value == 2 * volumes }
    XCTAssertTrue(again, "answered once the pause ends")
    let finished = await waitUntil { sidebar.capacityTask == nil }
    XCTAssertTrue(finished)
    XCTAssertEqual(reads.value, 2 * volumes, "no read nobody asked for")
  }

  func testNothingIsReadUntilAsked() async throws {
    let reads = ReadCount()
    let maybeSidebar = await sidebar(reads: reads, available: 1)
    let sidebar = try XCTUnwrap(maybeSidebar)
    defer { sidebar.retire() }
    try await Task.sleep(for: .milliseconds(400))  // longer than the pause between reads
    XCTAssertEqual(reads.value, 0)
  }
}
