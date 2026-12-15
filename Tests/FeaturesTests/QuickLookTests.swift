import XCTest

/// Quick Look from the pane's side: what the panel is given, and how it
/// follows the selection. The panel itself is AppKit and never shown here.
@MainActor
final class QuickLookTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func paneWithPictures() async throws -> PaneModel {
    for name in ["c.png", "a.png", "b.png"] { try harness.file(name) }
    return await harness.pane()
  }

  private func id(_ name: String, in pane: PaneModel) throws -> FileItem.ID {
    try XCTUnwrap(pane.items.first { $0.name == name }).id
  }

  /// Several items are browsed in the panel: the arrows wrap, Home and End jump.
  func testPanelMovesWrapAndJump() {
    XCTAssertEqual(QuickLookPanel.index(.next, from: 0, count: 3), 1)
    XCTAssertEqual(QuickLookPanel.index(.next, from: 2, count: 3), 0)
    XCTAssertEqual(QuickLookPanel.index(.previous, from: 0, count: 3), 2)
    XCTAssertEqual(QuickLookPanel.index(.first, from: 2, count: 3), 0)
    XCTAssertEqual(QuickLookPanel.index(.last, from: 0, count: 3), 2)
    XCTAssertEqual(QuickLookPanel.index(.next, from: 0, count: 1), 0)
    XCTAssertEqual(QuickLookPanel.index(.last, from: 5, count: 0), 0, "no items")
  }

  func testSpaceShowsTheSelectionInListingOrderAndClosesAgain() async throws {
    let pane = try await paneWithPictures()
    pane.selection = [try id("c.png", in: pane), try id("a.png", in: pane)]

    pane.toggleQuickLook()
    XCTAssertEqual(pane.quickLookItems?.map(\.lastPathComponent), ["a.png", "c.png"])
    pane.toggleQuickLook()
    XCTAssertNil(pane.quickLookItems)
  }

  func testNothingSelectedOpensNothing() async throws {
    let pane = try await paneWithPictures()
    pane.toggleQuickLook()
    XCTAssertNil(pane.quickLookItems)
  }

  /// One item: the panel's arrows move the selection, and the look follows it.
  func testWhileOpenTheLookFollowsTheSelection() async throws {
    let pane = try await paneWithPictures()
    pane.selection = [try id("a.png", in: pane)]
    pane.toggleQuickLook()

    pane.moveSelection(by: 1)
    XCTAssertEqual(pane.quickLookItems?.map(\.lastPathComponent), ["b.png"])
    pane.selectLast()
    XCTAssertEqual(pane.quickLookItems?.map(\.lastPathComponent), ["c.png"], "End in the panel")
    pane.moveSelection(by: -1)
    pane.clearSelection()
    XCTAssertEqual(
      pane.quickLookItems?.map(\.lastPathComponent), ["b.png"],
      "an emptied selection leaves the last look")
    pane.selection = [try id("a.png", in: pane), try id("c.png", in: pane)]
    XCTAssertEqual(pane.quickLookItems?.map(\.lastPathComponent), ["a.png", "c.png"])
  }

  func testWhileClosedTheSelectionOpensNothing() async throws {
    let pane = try await paneWithPictures()
    pane.selection = [try id("a.png", in: pane)]
    pane.moveSelection(by: 1)
    XCTAssertNil(pane.quickLookItems)
  }

  private func paneInsideZip() async throws -> PaneModel {
    let src = try harness.dir("src")
    try harness.file("a.txt", in: src, bytes: 5)
    try harness.file("notes.md", in: src, bytes: 7)
    let zip = try harness.zip(src, as: "x.zip")
    let pane = await harness.pane()
    pane.open([zip.path])
    _ = await waitUntil {
      pane.isInsideArchive && !pane.isLoading && pane.items.contains { $0.name == "a.txt" }
    }
    return pane
  }

  func testAnArchiveEntryIsExtractedAndShownAlone() async throws {
    let pane = try await paneInsideZip()
    pane.selection = Set(pane.items.map(\.id))

    pane.toggleQuickLook()
    let shown = await waitUntil { pane.quickLookItems != nil }
    XCTAssertTrue(shown)
    let items = try XCTUnwrap(pane.quickLookItems)
    XCTAssertEqual(items.count, 1, "only the first entry is extracted")
    XCTAssertTrue(items[0].isFileURL)
    XCTAssertEqual(items[0].lastPathComponent, "a.txt")
  }

  func testClosingDuringTheExtractionKeepsItClosed() async throws {
    let pane = try await paneInsideZip()
    let entry = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })
    pane.selection = [entry.id]

    pane.toggleQuickLook()
    pane.closeQuickLook()
    // The extraction task was queued before this call suspends, so it is
    // running (or done) when this returns; then wait for it to finish.
    _ = try await pane.localURLs(for: [entry.url], retry: {})
    _ = await waitUntil { !pane.isMutating }
    XCTAssertNil(pane.quickLookItems, "a late extraction must not reopen Quick Look")
  }
}
