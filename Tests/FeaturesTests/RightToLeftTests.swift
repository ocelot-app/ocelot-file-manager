import SwiftUI
import XCTest

/// A right-to-left layout mirrors the screen: the arrows, the symbols that
/// name a side and the code that mixes measured frames (x from the left)
/// with offsets (mirrored by SwiftUI) must follow it.
final class RightToLeftTests: XCTestCase {
  func testArrowKeysFollowReadingOrder() {
    XCTAssertEqual(PaneKey.left.inReadingOrder(rightToLeft: false), .left)
    XCTAssertEqual(PaneKey.right.inReadingOrder(rightToLeft: false), .right)
    XCTAssertEqual(
      PaneKey.left.inReadingOrder(rightToLeft: true), .right,
      "in a right-to-left layout the next item and Forward are on the left")
    XCTAssertEqual(PaneKey.right.inReadingOrder(rightToLeft: true), .left)
    for key in [PaneKey.up, .down, .space, .returnKey, .home, .end] {
      XCTAssertEqual(key.inReadingOrder(rightToLeft: true), key, "only ← and → have a side")
    }
  }

  func testCommandArrowsGoBackInReadingOrder() {
    let back = PaneKeyMap.action(
      for: PaneKey.right.inReadingOrder(rightToLeft: true), command: true, shift: false,
      hasSelection: false)
    XCTAssertEqual(back, .command(.goBack), "⌘→ goes Back where Back points right")
  }

  func testSidedSymbolsMirror() {
    XCTAssertEqual(
      DirectionalSymbol.name("arrow.turn.left.up", in: .leftToRight), "arrow.turn.left.up")
    XCTAssertEqual(
      DirectionalSymbol.name("arrow.turn.left.up", in: .rightToLeft), "arrow.turn.right.up")
    XCTAssertEqual(
      DirectionalSymbol.name("chevron.backward", in: .rightToLeft), "chevron.backward",
      "forward and backward flip by themselves")
    XCTAssertEqual(DirectionalSymbol.name("trash", in: .rightToLeft), "trash")
  }

  func testTabFramesInReadingOrder() {
    let frame = CGRect(x: 10, y: 0, width: 130, height: 32)
    XCTAssertEqual(
      TabBarView.readingOrder(frame, contentWidth: 400, rightToLeft: false), frame)
    let mirrored = TabBarView.readingOrder(frame, contentWidth: 400, rightToLeft: true)
    XCTAssertEqual(mirrored.minX, 260, "a tab 10 pt from the left is 260 pt along a 400 pt strip")
    XCTAssertEqual(mirrored.width, 130)
    XCTAssertEqual(mirrored.maxX, 390)
  }
}
