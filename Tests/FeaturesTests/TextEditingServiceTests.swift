import AppKit
import XCTest

/// Cut, Copy, Paste, Select All, Undo and Redo reach the text that has the
/// keyboard (a rename field, a sheet) instead of acting on files. Nothing
/// here writes the general pasteboard: Copy and Cut are checked through the
/// validation step only.
@MainActor
final class TextEditingServiceTests: XCTestCase {
  private var window: NSWindow!

  override func setUp() {
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() {
    window.close()
    window = nil
  }

  private func key(
    _ characters: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = .command
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: 0, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
  }

  /// A field with `text` that has the keyboard, its field editor returned.
  private func editing(_ field: NSTextField, text: String) throws -> NSText {
    field.stringValue = text
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    return try XCTUnwrap(window.firstResponder as? NSText, "the field editor has the keyboard")
  }

  func testTheShortcutsAreRecognisedOnLatinAndCyrillicLayouts() throws {
    let cases: [(String, UInt16, NSEvent.ModifierFlags, TextEditingService.Action?)] = [
      ("x", 0x07, .command, .cut),
      ("c", 0x08, .command, .copy),
      ("v", 0x09, .command, .paste),
      ("a", 0x00, .command, .selectAll),
      ("z", 0x06, .command, .undo),
      ("Z", 0x06, [.command, .shift], .redo),
      ("y", 0x10, .command, .redo),
      ("н", 0x10, .command, .redo),  // Cyrillic en on the Y key
      ("z", 0x10, .command, .undo),  // German Z on the US Y key
      ("Y", 0x10, [.command, .shift], nil),
      ("с", 0x08, .command, .copy),  // Cyrillic es on the C key: by position
      ("c", 0x22, .command, .copy),  // Dvorak's C sits elsewhere: by the letter typed
      ("j", 0x08, .command, nil),  // Dvorak's J on the US C key is not Copy
      ("c", 0x08, [.command, .option], nil),
      ("c", 0x08, [], nil),
      ("x", 0x07, [.command, .shift], nil),
    ]
    for (characters, code, modifiers, expected) in cases {
      let event = try key(characters, keyCode: code, modifiers)
      XCTAssertEqual(
        TextEditingService.action(for: event), expected, "\(characters) \(modifiers.rawValue)")
    }
  }

  func testSelectAllReachesTheFieldThatHasTheKeyboard() throws {
    let editor = try editing(NSTextField(), text: "Report 2026.pdf")
    editor.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertTrue(TextEditingService.perform(.selectAll, in: window))
    XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 15))
  }

  func testTheShortcutIsTakenWhileTextHasTheKeyboardAndPassedOnOtherwise() throws {
    let selectAll = try key("a", keyCode: 0x00)
    XCTAssertTrue(window.makeFirstResponder(window.contentView))
    XCTAssertNotNil(TextEditingService.handle(selectAll, in: window), "files get it")
    XCTAssertFalse(TextEditingService.perform(.copy, in: window))
    _ = try editing(NSTextField(), text: "name")
    XCTAssertNil(TextEditingService.handle(selectAll, in: window), "the text took it")
    let typing = try key("a", keyCode: 0x00, [])
    XCTAssertNotNil(TextEditingService.handle(typing, in: window), "typing is untouched")
  }

  func testAPasswordFieldTurnsDownCopyAndCut() throws {
    let password = try editing(NSSecureTextField(), text: "secret")
    XCTAssertFalse(TextEditingService.allows(.copy, password))
    XCTAssertFalse(TextEditingService.allows(.cut, password))
    XCTAssertTrue(TextEditingService.allows(.selectAll, password))
    let plain = try editing(NSTextField(), text: "name")
    plain.selectedRange = NSRange(location: 0, length: 4)
    XCTAssertTrue(TextEditingService.allows(.copy, plain))
  }

  /// A menu command of the files has this key too: the text must take it first.
  func testCommandYInATextNeverRepeatsAFileStep() throws {
    let redo = try key("y", keyCode: 0x10)
    XCTAssertNotNil(TextEditingService.handle(redo, in: window), "no text: the files' Redo")
    _ = try editing(NSSearchField(), text: "report")
    XCTAssertNil(TextEditingService.handle(redo, in: window))
  }

  func testUndoWhileEditingNeverReachesTheFiles() throws {
    _ = try editing(NSTextField(), text: "name")
    XCTAssertTrue(TextEditingService.perform(.undo, in: window), "taken even with nothing to undo")
    XCTAssertTrue(TextEditingService.perform(.redo, in: window))
  }
}
