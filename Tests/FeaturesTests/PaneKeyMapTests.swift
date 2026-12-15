import XCTest

/// One key table for the list (NSTableView) and every SwiftUI pane view, so
/// the two can no longer drift apart.
final class PaneKeyMapTests: XCTestCase {
  private func action(
    _ key: PaneKey, command: Bool = false, shift: Bool = false, selected: Bool = true
  ) -> PaneKeyAction? {
    PaneKeyMap.action(for: key, command: command, shift: shift, hasSelection: selected)
  }

  func testDeletionKeys() {
    XCTAssertEqual(action(.backspace), .command(.moveToTrash))
    XCTAssertEqual(action(.forwardDelete), .command(.moveToTrash))
    XCTAssertEqual(action(.backspace, shift: true), .command(.deletePermanently))
    XCTAssertEqual(
      action(.backspace, selected: false), .command(.goBack),
      "Backspace with nothing selected goes Back")
    XCTAssertNil(
      action(.forwardDelete, selected: false), "forward delete with nothing selected does nothing")
  }

  func testArrowsNeedCommandAndDownOpens() {
    XCTAssertEqual(action(.left, command: true), .command(.goBack))
    XCTAssertEqual(action(.right, command: true), .command(.goForward))
    XCTAssertEqual(action(.up, command: true), .command(.goUp))
    XCTAssertEqual(
      action(.down, command: true), .openSelection, "⌘↓ opens in every view, not only the list")
    for key in [PaneKey.left, .right, .up, .down] {
      XCTAssertNil(action(key), "plain arrows move the selection in the view")
    }
  }

  func testTheOtherKeys() {
    XCTAssertEqual(action(.space), .command(.quickLook))
    XCTAssertEqual(action(.returnKey), .openSelection)
    XCTAssertEqual(action(.escape), .clearSelectionOrSearch)
    XCTAssertEqual(action(.f2), .command(.rename))
    XCTAssertEqual(action(.home), .selectFirst)
    XCTAssertEqual(action(.end), .selectLast)
  }

  func testTheViewKeyEquivalentsMapToPaneKeys() {
    XCTAssertEqual(PaneView.paneKey(.downArrow), .down)
    XCTAssertEqual(PaneView.paneKey(.delete), .backspace)
    XCTAssertEqual(PaneView.paneKey(.deleteForward), .forwardDelete)
    XCTAssertNil(PaneView.paneKey(.tab))
  }
}
