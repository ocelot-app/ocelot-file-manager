import AppKit

/// A question with two answers that the app asks by itself, not as the
/// result of a click: the user may be in another app when it comes.
enum ChoiceAlert {
  /// At launch a question can come before the first window: it waits this
  /// long for one, then shows as a window of its own.
  private static let waitForWindow: Duration = .seconds(5)
  private static let windowPoll: Duration = .milliseconds(100)

  /// True for `confirm`. Return picks `confirm`; no key picks `refuse`, so
  /// a key pressed out of habit never gives the answer that loses something.
  /// A sheet on the front window, so the other windows stay usable.
  @MainActor
  static func confirms(title: String, message: String, confirm: String, refuse: String) async
    -> Bool
  {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: confirm)
    alert.addButton(withTitle: refuse).keyEquivalent = ""
    WindowService.requestAttention()
    let deadline = ContinuousClock.now + waitForWindow
    while frontWindow == nil, ContinuousClock.now < deadline {
      try? await Task.sleep(for: windowPoll)
    }
    guard let window = frontWindow else { return alert.runModal() == .alertFirstButtonReturn }
    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
  }

  @MainActor
  private static var frontWindow: NSWindow? {
    NSApp.mainWindow ?? NSApp.keyWindow
  }
}
