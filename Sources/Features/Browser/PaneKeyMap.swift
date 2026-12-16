import AppKit

/// The keys a pane answers, in one table for every place that receives them:
/// SwiftUI's `onKeyPress` (grid, search results), the list's NSTableView,
/// which is first responder and never shows SwiftUI the key, and the
/// gallery's window-level monitor.
enum PaneKey: Equatable {
  case space, returnKey, backspace, forwardDelete, escape, f2, home, end
  case left, right, up, down

  /// The pane key an AppKit key event carries, if any.
  init?(event: NSEvent) {
    guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
    switch scalar {
    case " ": self = .space
    case "\r", "\u{3}": self = .returnKey
    case "\u{7f}": self = .backspace
    case UnicodeScalar(NSDeleteFunctionKey): self = .forwardDelete
    case "\u{1b}": self = .escape
    case UnicodeScalar(NSF2FunctionKey): self = .f2
    case UnicodeScalar(NSHomeFunctionKey): self = .home
    case UnicodeScalar(NSEndFunctionKey): self = .end
    case UnicodeScalar(NSLeftArrowFunctionKey): self = .left
    case UnicodeScalar(NSRightArrowFunctionKey): self = .right
    case UnicodeScalar(NSUpArrowFunctionKey): self = .up
    case UnicodeScalar(NSDownArrowFunctionKey): self = .down
    default: return nil
    }
  }

  /// The key in reading order. ← and → name sides of the screen, but the
  /// pane thinks in reading order (← back, the previous item): in a
  /// right-to-left layout the next item and Forward are on the left.
  func inReadingOrder(rightToLeft: Bool) -> PaneKey {
    guard rightToLeft else { return self }
    switch self {
    case .left: return .right
    case .right: return .left
    default: return self
    }
  }
}

enum PaneKeyAction: Equatable {
  case command(CommandID)
  case openSelection
  case selectFirst
  case selectLast
  /// Clears the selection, or the search when nothing is selected.
  case clearSelectionOrSearch
}

enum PaneKeyMap {
  /// What `key` does; nil when the pane leaves it to someone else (plain
  /// arrows move the selection in the view itself).
  static func action(for key: PaneKey, command: Bool, shift: Bool, hasSelection: Bool)
    -> PaneKeyAction?
  {
    switch key {
    case .space: return .command(.quickLook)
    case .returnKey: return .openSelection
    case .backspace, .forwardDelete:
      // Backspace with nothing selected goes Back, as in a web browser; forward delete then does nothing.
      guard hasSelection else { return key == .backspace ? .command(.goBack) : nil }
      return .command(shift ? .deletePermanently : .moveToTrash)
    case .escape: return .clearSelectionOrSearch
    case .f2: return .command(.rename)
    case .home: return .selectFirst
    case .end: return .selectLast
    case .left: return command ? .command(.goBack) : nil
    case .right: return command ? .command(.goForward) : nil
    case .up: return command ? .command(.goUp) : nil
    case .down: return command ? .openSelection : nil
    }
  }

  /// The gallery's strip is one row: plain ←↑ go back one item, →↓ forward.
  static func galleryStep(for key: PaneKey) -> Int? {
    switch key {
    case .left, .up: return -1
    case .right, .down: return 1
    default: return nil
    }
  }
}

extension PaneModel {
  /// Runs the pane's answer to `key`; false when the key is not the pane's.
  func handle(_ key: PaneKey, command: Bool, shift: Bool, registry: CommandRegistry) -> Bool {
    // A name field that holds the keyboard answers Escape itself, so one that
    // reaches the pane means the field lost the keyboard (or never got it):
    // without this the rename could not be ended from the keyboard at all.
    if key == .escape, renamingID != nil {
      cancelRename()
      return true
    }
    guard !isEditingText,
      let action = PaneKeyMap.action(
        for: key, command: command, shift: shift, hasSelection: !selection.isEmpty)
    else { return false }
    switch action {
    case .command(let id): registry.perform(id, pane: self)
    case .openSelection: openSelection()
    case .selectFirst: selectFirst()
    case .selectLast: selectLast()
    case .clearSelectionOrSearch:
      if selection.isEmpty && showsSearchResults { clearSearch() } else { clearSelection() }
    }
    return true
  }

  /// The gallery's answer to `key`: arrows step through the strip (with
  /// Shift they extend the selection), everything else is what any pane does.
  func handleGalleryKey(_ key: PaneKey, command: Bool, shift: Bool, registry: CommandRegistry)
    -> Bool
  {
    guard !command, let offset = PaneKeyMap.galleryStep(for: key) else {
      return handle(key, command: command, shift: shift, registry: registry)
    }
    guard !isEditingText else { return false }
    if shift {
      extendSelection(by: offset)
    } else {
      moveSelection(by: offset)
    }
    return true
  }
}
