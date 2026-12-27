import AppKit

/// A question with two answers that the app asks by itself, not as the
/// result of a click: the user may be in another app when it comes.
enum ChoiceAlert {
  enum Answer: Equatable {
    case confirmed, refused
    /// The question went away without an answer: Ocelot quits, or the
    /// window under it closed. Never to be taken for one of the two.
    case none
  }

  /// How often a file window is looked for while there is none.
  private static let windowPoll: Duration = .seconds(1)

  /// Return picks `confirm`; no key picks `refuse`, so a key pressed out of
  /// habit never gives the answer that loses something. A sheet on the front
  /// file window: the other windows stay usable, and so does the app while
  /// the question is open, quitting included. Without a file window the
  /// question waits for one.
  @MainActor
  static func ask(title: String, message: String, confirm: String, refuse: String) async -> Answer {
    WindowService.requestAttention()
    while WindowService.frontFileWindow == nil {
      do { try await Task.sleep(for: windowPoll) } catch { return .none }
    }
    guard let window = WindowService.frontFileWindow else { return .none }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: confirm)
    alert.addButton(withTitle: refuse).keyEquivalent = ""
    // AppKit refuses to quit under a sheet otherwise.
    alert.window.preventsApplicationTerminationWhenModal = false
    return await answer(to: alert, on: window)
  }

  /// A window closed by the app takes its sheet along without a word to the
  /// sheet's handler, so the closing itself ends the wait.
  @MainActor
  private static func answer(to alert: NSAlert, on window: NSWindow) async -> Answer {
    let gate = OneShotGate()
    var closing: NSObjectProtocol?
    let answer: Answer = await withCheckedContinuation { continuation in
      closing = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { _ in
        if gate.claim() { continuation.resume(returning: .none) }
      }
      alert.beginSheetModal(for: window) { response in
        if gate.claim() { continuation.resume(returning: Self.answer(for: response)) }
      }
    }
    if let closing { NotificationCenter.default.removeObserver(closing) }
    return answer
  }

  /// Only a click on the second button refuses; an aborted sheet is no answer.
  static func answer(for response: NSApplication.ModalResponse) -> Answer {
    switch response {
    case .alertFirstButtonReturn: return .confirmed
    case .alertSecondButtonReturn: return .refused
    default: return .none
    }
  }
}
