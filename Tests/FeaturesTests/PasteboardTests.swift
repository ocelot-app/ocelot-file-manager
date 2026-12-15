import AppKit
import XCTest

/// Cut, Copy and Paste through the pane, on the harness's own pasteboard.
@MainActor
final class PasteboardTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func select(_ urls: [URL], in pane: PaneModel) {
    pane.selection = Set(urls.map(\.path))
  }

  func testCutThenPasteMovesAndEndsTheCut() async throws {
    let source = try harness.dir("from")
    let file = try harness.file("a.txt", in: source)
    let target = try harness.dir("to")
    let from = await harness.pane(at: source)
    select([file], in: from)
    from.cutSelection()
    XCTAssertTrue(harness.clipboard.isCutActive)
    XCTAssertEqual(harness.clipboard.activeCutPaths, [file.path])

    let to = await harness.pane(at: target)
    to.paste()
    let moved = await waitUntil {
      FileManager.default.fileExists(atPath: target.appendingPathComponent("a.txt").path)
        && !FileManager.default.fileExists(atPath: file.path)
    }
    XCTAssertTrue(moved, "a cut pastes as a move")
    let ended = await waitUntil { !harness.clipboard.isCutActive }
    XCTAssertTrue(ended, "the moved items are no longer cut")
  }

  func testCopyThenPasteCopies() async throws {
    let file = try harness.file("a.txt")
    let target = try harness.dir("to")
    let pane = await harness.pane()
    select([file], in: pane)
    pane.copySelection()
    XCTAssertFalse(harness.clipboard.isCutActive)
    let to = await harness.pane(at: target)
    to.paste()
    let copied = await waitUntil {
      FileManager.default.fileExists(atPath: target.appendingPathComponent("a.txt").path)
    }
    XCTAssertTrue(copied)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the original stays")
  }

  /// Another program writing the pasteboard ends the cut: a later Paste copies.
  func testAnExternalChangeCancelsTheCut() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    select([file], in: pane)
    pane.cutSelection()
    let board = harness.clipboard.pasteboard
    board.clearContents()
    board.writeObjects([file as NSURL])
    XCTAssertFalse(harness.clipboard.isCutActive)
    XCTAssertTrue(harness.clipboard.activeCutPaths.isEmpty)
  }

  /// A pasteboard written by another program: web links are not files, a
  /// path listed twice comes once, and the list stops at the limit.
  func testAForeignListIsFilteredDedupedAndCapped() throws {
    let board = harness.clipboard.pasteboard
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let web = try XCTUnwrap(URL(string: "https://example.com/c.txt"))
    board.clearContents()
    board.writeObjects([a as NSURL, web as NSURL, a as NSURL, b as NSURL])
    XCTAssertEqual(
      PasteboardService.fileURLs(on: board, limit: 10).map(\.lastPathComponent), ["a.txt", "b.txt"])
    XCTAssertEqual(PasteboardService.fileURLs(on: board, limit: 1).count, 1)
  }
}
