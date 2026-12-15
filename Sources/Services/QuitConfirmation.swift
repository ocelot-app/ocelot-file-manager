import AppKit

/// The question asked when quitting would leave something undone.
@MainActor
enum QuitConfirmation {
  /// True when the user chose to quit anyway. Return picks `stay`: a key
  /// pressed out of habit never quits past the warning.
  static func quitsAnyway(title: String, message: String, stay: String, quit: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: stay)
    alert.addButton(withTitle: quit)
    return alert.runModal() == .alertSecondButtonReturn
  }
}
