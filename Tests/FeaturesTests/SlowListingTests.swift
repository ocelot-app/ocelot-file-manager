import XCTest

/// Only a server is waited for: "Waiting for the server…" and Disconnect have
/// no place over an archive or a folder on a local disk.
@MainActor
final class SlowListingTests: XCTestCase {
  private var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testALocalFolderIsNoServer() async {
    let pane = await harness.pane()
    XCTAssertFalse(pane.waitsForServer)
    pane.isNetworkVolume = true
    XCTAssertTrue(pane.waitsForServer)
  }

  func testAnArchiveIsNoServerEvenOnANetworkVolume() async throws {
    let folder = try harness.dir("content")
    try harness.file("a.txt", in: folder)
    let archive = try harness.zip(folder, as: "content.zip")
    let pane = await harness.pane(at: ArchiveURL.root(of: archive))
    XCTAssertTrue(pane.isInsideArchive)
    XCTAssertEqual(pane.items.map(\.name), ["a.txt"])
    XCTAssertFalse(pane.waitsForServer)
    pane.isNetworkVolume = true
    XCTAssertFalse(pane.waitsForServer)
  }

  /// The mark appears while a listing hangs, and only where a server is asked.
  func testASlowListingIsMarkedOnlyOnAServer() async {
    let pane = await harness.pane()
    pane.startSlowTimer(generation: pane.loadGeneration, after: .milliseconds(20))
    try? await Task.sleep(for: .milliseconds(200))  // proves that no mark appears
    XCTAssertFalse(pane.isSlowVolume)
    pane.isNetworkVolume = true
    pane.startSlowTimer(generation: pane.loadGeneration, after: .milliseconds(20))
    let marked = await waitUntil { pane.isSlowVolume }
    XCTAssertTrue(marked)
  }

  /// Disconnect ejects a mounted share; anywhere else the button would do nothing.
  func testOnlyAMountedShareCanBeDisconnected() async throws {
    let folder = try harness.dir("content")
    try harness.file("a.txt", in: folder)
    let archive = try harness.zip(folder, as: "content.zip")
    let pane = await harness.pane()
    XCTAssertNil(pane.volumeToDisconnect, "a local folder")
    for location in [ArchiveURL.root(of: archive), URL(string: "sftp://host.test/folder")] {
      pane.currentURL = try XCTUnwrap(location)
      XCTAssertNil(pane.volumeToDisconnect, "\(pane.currentURL)")
    }
  }
}
