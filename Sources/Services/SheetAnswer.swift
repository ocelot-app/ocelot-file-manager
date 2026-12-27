import AppKit

/// Waits for the answer to a sheet. A window closed by the app takes its
/// sheet along without a word to the sheet's handler, so the closing itself
/// ends the wait, with `.abort`.
enum SheetAnswer {
  @MainActor
  static func wait(
    on window: NSWindow,
    begin: (@escaping (NSApplication.ModalResponse) -> Void) -> Void
  ) async -> NSApplication.ModalResponse {
    let gate = OneShotGate()
    var closing: NSObjectProtocol?
    let answer: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
      closing = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { _ in
        if gate.claim() { continuation.resume(returning: .abort) }
      }
      begin { response in
        if gate.claim() { continuation.resume(returning: response) }
      }
    }
    if let closing { NotificationCenter.default.removeObserver(closing) }
    return answer
  }
}
