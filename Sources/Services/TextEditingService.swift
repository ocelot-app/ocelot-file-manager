import AppKit

/// Cut, Copy, Paste, Select All, Undo and Redo for the text that has the
/// keyboard. The Edit menu's items act on files and replace the system's
/// own, which would hand these to a text field; so while a text field or
/// text view has the keyboard (a rename, the path or search field, a sheet,
/// Settings), its shortcuts and those menu items go to the text instead.
@MainActor
enum TextEditingService {
  enum Action: CaseIterable {
    case cut, copy, paste, selectAll, undo, redo
  }

  /// Sends the shortcuts to the text that has the keyboard before the menu
  /// sees them. Installed once, at launch, for every window.
  static func routeShortcutsToText() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      handle(event, in: event.window ?? NSApp.keyWindow)
    }
  }

  private static var monitor: Any?

  /// The event to pass on, or nil when the text took it.
  static func handle(_ event: NSEvent, in window: NSWindow?) -> NSEvent? {
    guard let action = action(for: event), perform(action, in: window) else { return event }
    return nil
  }

  /// `perform(_:in:)` in the key window: what a menu item acts on.
  @discardableResult
  static func perform(_ action: Action) -> Bool { perform(action, in: NSApp.keyWindow) }

  /// True when a text has the keyboard in `window`, even if it turned the
  /// action down (a password field does not copy): the keystroke belongs to
  /// the text then, never to the files.
  @discardableResult
  static func perform(_ action: Action, in window: NSWindow?) -> Bool {
    guard let editor = window?.firstResponder as? NSText else { return false }
    switch action {
    case .undo:
      if let manager = editor.undoManager, manager.canUndo { manager.undo() }
    case .redo:
      if let manager = editor.undoManager, manager.canRedo { manager.redo() }
    case .cut, .copy, .paste, .selectAll:
      if allows(action, editor) { editor.tryToPerform(selector(for: action), with: nil) }
    }
    return true
  }

  /// What the menu asks the text before sending the action: a password
  /// field turns Copy and Cut down, and calling them directly would skip that.
  static func allows(_ action: Action, _ editor: NSText) -> Bool {
    guard let validator = editor as? NSUserInterfaceValidations else { return true }
    let item = NSMenuItem(title: "", action: selector(for: action), keyEquivalent: "")
    return validator.validateUserInterfaceItem(item)
  }

  private static func selector(for action: Action) -> Selector {
    switch action {
    case .cut: return #selector(NSText.cut(_:))
    case .copy: return #selector(NSText.copy(_:))
    case .paste: return #selector(NSText.paste(_:))
    case .selectAll: return #selector(NSText.selectAll(_:))
    case .undo: return #selector(UndoManager.undo)
    case .redo: return #selector(UndoManager.redo)
    }
  }

  /// The editing shortcut an event stands for: ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z, ⇧⌘Z
  /// and ⌘Y, which redoes like ⇧⌘Z.
  static func action(for event: NSEvent) -> Action? {
    guard event.type == .keyDown, let key = shortcutLetter(of: event) else { return nil }
    let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if modifiers == [.command, .shift] { return key == "z" ? .redo : nil }
    guard modifiers == .command else { return nil }
    switch key {
    case "x": return .cut
    case "c": return .copy
    case "v": return .paste
    case "a": return .selectAll
    case "z": return .undo
    case "y": return .redo
    default: return nil
    }
  }

  /// The letter as typed on a Latin layout (Dvorak too); on Cyrillic and
  /// other non-Latin layouts, the key's position, as macOS reads Command
  /// shortcuts there.
  private static func shortcutLetter(of event: NSEvent) -> String? {
    if let typed = event.charactersIgnoringModifiers?.lowercased(), typed.count == 1,
      typed.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic })
    {
      return typed
    }
    return lettersByKeyCode[event.keyCode]
  }

  /// The US-layout key codes of the letters above (kVK_ANSI_A, _Z, _X, _C, _V, _Y).
  private static let lettersByKeyCode: [UInt16: String] = [
    0x00: "a", 0x06: "z", 0x07: "x", 0x08: "c", 0x09: "v", 0x10: "y",
  ]
}
