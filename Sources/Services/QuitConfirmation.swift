import AppKit

/// The question asked when quitting would leave something undone.
@MainActor
enum QuitConfirmation {
  /// True when the user chose to quit anyway. Return and Escape pick `stay`:
  /// a key pressed out of habit never quits past the warning.
  static func quitsAnyway(title: String, message: String, stay: String, quit: String) -> Bool {
    let alert = alert(title: title, message: message, stay: stay, quit: quit)
    let stayButton = alert.buttons.first
    let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard isEscape(event) else { return event }
      stayButton?.performClick(nil)
      return nil
    }
    defer { if let escape { NSEvent.removeMonitor(escape) } }
    return alert.runModal() == .alertSecondButtonReturn
  }

  /// Return is set by hand: AppKit gives a button called "Cancel" only
  /// Escape, in the language of the app, and leaves Return without a button.
  /// A button has one key, so Escape is watched for beside it.
  static func alert(title: String, message: String, stay: String, quit: String) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: stay).keyEquivalent = "\r"
    alert.addButton(withTitle: quit).keyEquivalent = ""
    return alert
  }

  static func isEscape(_ event: NSEvent) -> Bool {
    event.type == .keyDown && event.charactersIgnoringModifiers == "\u{1b}"
  }
}
