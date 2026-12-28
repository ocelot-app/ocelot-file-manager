import AppKit
import XCTest

/// The keys of the question that Quit asks: Return stays in the app, and no
/// key quits.
@MainActor
final class QuitConfirmationTests: XCTestCase {
  /// "Cancel" is the title AppKit gives Escape in place of Return.
  func testReturnPicksTheButtonThatStays() {
    for stay in ["Cancel", "Review Changes…"] {
      let alert = QuitConfirmation.alert(
        title: "Quit?", message: "Work is running.", stay: stay, quit: "Quit Anyway")
      alert.layout()
      XCTAssertEqual(alert.buttons.map(\.title), [stay, "Quit Anyway"])
      XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["\r", ""], stay)
    }
  }

  func testEscapeIsKnownByItsCharacter() throws {
    XCTAssertTrue(QuitConfirmation.isEscape(try key("\u{1b}", code: 53)))
    XCTAssertFalse(QuitConfirmation.isEscape(try key("\r", code: 36)))
  }

  private func key(_ characters: String, code: UInt16) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code))
  }
}
