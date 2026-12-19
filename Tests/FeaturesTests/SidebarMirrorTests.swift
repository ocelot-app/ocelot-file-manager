import Foundation
import XCTest

/// The sidebar's insurance against a hypothetical race: its own mirror of
/// one pane's folder must not navigate another pane, and nothing it notes
/// may ever swallow a row the user picks.
final class SidebarMirrorTests: XCTestCase {
  private let paneA = NSObject()
  private let paneB = NSObject()
  private var a: ObjectIdentifier { ObjectIdentifier(paneA) }
  private var b: ObjectIdentifier { ObjectIdentifier(paneB) }

  func testARowTheUserPicksNavigates() {
    var mirror = SidebarMirror()
    XCTAssertTrue(mirror.shouldChoose("/f", activePane: a))
  }

  func testAMirrorOfTheActivePaneChoosesAsBefore() {
    var mirror = SidebarMirror()
    mirror.willMirror("/f", for: a)
    XCTAssertTrue(mirror.shouldChoose("/f", activePane: a), "choose() finds the pane already there")
  }

  /// The race itself: tab B's folder mirrored, tab A active when it is reported.
  func testAMirrorOfAnotherPaneDoesNotNavigateTheActiveOne() {
    var mirror = SidebarMirror()
    mirror.willMirror("/f", for: b)
    XCTAssertFalse(mirror.shouldChoose("/f", activePane: a))
  }

  /// Back on A, its own mirror may be reported before or after B's.
  func testBothOrdersOfTwoMirrorsAreTold() {
    var mirror = SidebarMirror()
    mirror.willMirror("/f", for: b)
    mirror.willMirror("/x", for: a)
    XCTAssertFalse(mirror.shouldChoose("/f", activePane: a))
    XCTAssertTrue(mirror.shouldChoose("/x", activePane: a))

    var reversed = SidebarMirror()
    reversed.willMirror("/f", for: b)
    reversed.willMirror("/x", for: a)
    XCTAssertTrue(reversed.shouldChoose("/x", activePane: a), "B's mirror was overtaken")
    XCTAssertTrue(
      reversed.shouldChoose("/f", activePane: a), "then /f is the user's pick, and navigates")
  }

  /// The folder another tab shows stays reachable from the tree.
  func testTheUserCanPickTheFolderAnotherTabShows() {
    var mirror = SidebarMirror()
    mirror.willMirror("/f", for: b)
    XCTAssertTrue(mirror.shouldChoose("/q", activePane: a), "the user's pick")
    XCTAssertTrue(mirror.shouldChoose("/f", activePane: a), "the note went with it")
  }

  func testAClearedSelectionDropsWhatIsNoted() {
    var mirror = SidebarMirror()
    mirror.willMirror("/f", for: b)
    XCTAssertTrue(mirror.shouldChoose(nil, activePane: a))
    XCTAssertTrue(mirror.shouldChoose("/f", activePane: a))
  }

  /// Mirrors that are never reported cannot pile up.
  func testUnreportedMirrorsStayBounded() {
    var mirror = SidebarMirror()
    for index in 0..<1_000 { mirror.willMirror("/m\(index)", for: b) }
    XCTAssertTrue(mirror.shouldChoose("/m0", activePane: a), "the oldest notes were dropped")
    mirror.willMirror("/f", for: b)
    XCTAssertFalse(mirror.shouldChoose("/f", activePane: a), "a fresh note still counts")
  }
}
