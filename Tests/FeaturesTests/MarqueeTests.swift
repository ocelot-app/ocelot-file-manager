import CoreGraphics
import XCTest

final class MarqueeTests: XCTestCase {
  func testTheRectangleIsTheSameWhicheverWayTheDragGoes() {
    let down = Marquee.rect(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 50, y: 80))
    let up = Marquee.rect(from: CGPoint(x: 50, y: 80), to: CGPoint(x: 10, y: 20))
    XCTAssertEqual(down, CGRect(x: 10, y: 20, width: 40, height: 60))
    XCTAssertEqual(up, down)
  }

  func testAStraightDragStillTouchesWhatItCrosses() {
    let line = Marquee.rect(from: CGPoint(x: 30, y: 0), to: CGPoint(x: 30, y: 100))
    XCTAssertEqual(line.width, 1)
    let frames = ["a": CGRect(x: 20, y: 40, width: 20, height: 20)]
    XCTAssertEqual(Marquee.hits(line, in: frames), ["a"])
  }

  func testHitsAreTheFramesTheRectangleTouches() {
    let frames = [
      "a": CGRect(x: 0, y: 0, width: 50, height: 50),
      "b": CGRect(x: 60, y: 0, width: 50, height: 50),
      "c": CGRect(x: 0, y: 60, width: 50, height: 50),
    ]
    let band = CGRect(x: 40, y: 10, width: 30, height: 20)
    XCTAssertEqual(Marquee.hits(band, in: frames), ["a", "b"], "a corner is enough")
    XCTAssertTrue(Marquee.hits(CGRect(x: 200, y: 200, width: 5, height: 5), in: frames).isEmpty)
  }

  func testModesCombineWithWhatWasSelected() {
    let base: Set<String> = ["a", "b"]
    let hits: Set<String> = ["b", "c"]
    XCTAssertEqual(Marquee.selection(base: base, hits: hits, mode: .replace), ["b", "c"])
    XCTAssertEqual(Marquee.selection(base: base, hits: hits, mode: .extend), ["a", "b", "c"])
    XCTAssertEqual(Marquee.selection(base: base, hits: hits, mode: .toggle), ["a", "c"])
    XCTAssertEqual(Marquee.Mode(command: true, shift: true), .toggle, "⌘ wins, as with ⌘-click")
    XCTAssertEqual(Marquee.Mode(command: false, shift: true), .extend)
    XCTAssertEqual(Marquee.Mode(command: false, shift: false), .replace)
  }
}
