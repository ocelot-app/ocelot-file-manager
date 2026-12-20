import AppKit

/// Current modifier state, for menus that change meaning with Shift held.
@MainActor
enum InputState {
  static var isShiftDown: Bool { NSEvent.modifierFlags.contains(.shift) }
  static var isCommandDown: Bool { NSEvent.modifierFlags.contains(.command) }
  static var isOptionDown: Bool { NSEvent.modifierFlags.contains(.option) }
  /// The user's double-click speed (System Settings ▸ Mouse/Trackpad).
  static var doubleClickInterval: TimeInterval { NSEvent.doubleClickInterval }
  /// Click count of the mouse event being handled (2 on the second click of a
  /// double-click). Only mouse events carry one: `clickCount` on any other
  /// event type raises an ObjC exception, which unwinds through Swift frames
  /// and corrupts the task state (silent dead Tasks, later SIGSEGVs in SwiftUI).
  static var clickCount: Int {
    guard let event = NSApp.currentEvent else { return 1 }
    switch event.type {
    case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown,
      .otherMouseUp:
      return event.clickCount
    default:
      return 1
    }
  }
}

/// The modifier keys and the click count one handler acts on, read once.
struct InputSnapshot: Equatable {
  var isShiftDown = false
  var isCommandDown = false
  var isOptionDown = false
  var clickCount = 1

  /// No key held, a single click.
  static let plain = InputSnapshot()

  @MainActor static var current: InputSnapshot {
    InputSnapshot(
      isShiftDown: InputState.isShiftDown, isCommandDown: InputState.isCommandDown,
      isOptionDown: InputState.isOptionDown, clickCount: InputState.clickCount)
  }
}
