import SwiftUI

/// Keyboard shortcut of a built-in command, declared once: the menu bar binds
/// it and toolbar tooltips print it, so the two can never disagree.
struct BuiltinShortcut {
  let key: KeyEquivalent
  let modifiers: EventModifiers

  init(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command) {
    self.key = key
    self.modifiers = modifiers
  }

  /// Both answer to the same keystroke.
  func sameKeys(as other: BuiltinShortcut) -> Bool {
    key.character == other.key.character && modifiers == other.modifiers
  }

  /// "⇧⌘N" — macOS order: control, option, shift, command.
  var display: String {
    var text = ""
    if modifiers.contains(.control) { text += "⌃" }
    if modifiers.contains(.option) { text += "⌥" }
    if modifiers.contains(.shift) { text += "⇧" }
    if modifiers.contains(.command) { text += "⌘" }
    return text + Self.glyph(for: key)
  }

  private static func glyph(for key: KeyEquivalent) -> String {
    switch key {
    case .upArrow: return "↑"
    case .downArrow: return "↓"
    case .leftArrow: return "←"
    case .rightArrow: return "→"
    case .delete: return "⌫"
    case .deleteForward: return "⌦"
    case .return: return "↩"
    case .space: return "␣"
    default: return String(key.character).uppercased()
    }
  }
}

extension BuiltinShortcut {
  /// Keys a module may not take although no listed command uses them: the
  /// hidden ⌘Y redo alias and the system's own app and window keys.
  static let reserved: [BuiltinShortcut] = [
    .init("y"), .init("n"), .init(","), .init("q"), .init("h"), .init("h", [.command, .option]),
    .init("m"),
  ]

  static let table: [CommandID: BuiltinShortcut] = [
    .newTab: .init("t"),
    .ejectVolume: .init("e"),
    .newFolder: .init("n", [.command, .shift]),
    .open: .init("o"),
    .rename: .init("r", [.command, .shift]),
    .duplicate: .init("d"),
    .getInfo: .init("i", [.command, .option]),
    .moveToTrash: .init(.delete),
    .deletePermanently: .init(.delete, [.command, .shift]),
    .closeTab: .init("w"),
    .closeWindow: .init("w", [.command, .shift]),
    .previousTab: .init("[", [.command, .shift]),
    .nextTab: .init("]", [.command, .shift]),
    .cut: .init("x"),
    .copy: .init("c"),
    .paste: .init("v"),
    .selectAll: .init("a"),
    .undo: .init("z"),
    .redo: .init("z", [.command, .shift]),
    .viewGridSmall: .init("1"),
    .viewGridMedium: .init("2"),
    .viewGridLarge: .init("3"),
    .viewList: .init("4"),
    .viewGallery: .init("5"),
    .zoomIn: .init("="),
    .zoomOut: .init("-"),
    .zoomReset: .init("0"),
    .find: .init("f"),
    // ⌘H and ⌥⌘H stay the system's Hide Ocelot / Hide Others, as in every Mac app.
    .toggleHidden: .init("h", [.command, .control]),
    .reload: .init("r"),
    .toggleSidebar: .init("s", [.command, .control]),
    .goBack: .init("["),
    .goForward: .init("]"),
    .goUp: .init(.upArrow),
    .editPath: .init("l"),
    .connectToServer: .init("k"),
    .makeAlias: .init("a", [.command, .control]),
  ]

  /// Commands on files whose keys must not fire while a search is typed: ⌘⌫
  /// there clears the text, never the selected files. (⌘X, ⌘C, ⌘V, ⌘A and ⌘Z
  /// reach the text before the menu does: TextEditingService.)
  static let heldWhileSearching: Set<CommandID> = [
    .newFolder, .open, .rename, .duplicate, .moveToTrash, .deletePermanently, .makeAlias,
    .ejectVolume,
  ]

  static func of(_ id: CommandID) -> BuiltinShortcut? { table[id] }
}
