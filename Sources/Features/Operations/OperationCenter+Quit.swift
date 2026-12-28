import Foundation

/// What Quit has to know: the process ends within seconds, whatever runs.
extension OperationCenter {
  /// What quitting now would cut short, nil when nothing runs: a copy stops
  /// with a part of its items in place, an extraction with a part of the
  /// archive under the folder's final name, and nothing says later that the
  /// result is not whole.
  var quitWarning: String? {
    guard isRunning || undo.isReplaying || changesInPanes > 0 else { return nil }
    return String(
      localized:
        "A file operation is still running. If you quit now, it stops, and its result stays incomplete. Operations that wait in line do not start."
    )
  }

  /// Runs a pane's own change to files (extract, compress, delete, rename):
  /// it takes no slot, so it is counted for Quit alone. A count and not a
  /// flag: each pane may run one.
  func changingFiles(_ body: () async throws -> Void) async rethrows {
    changesInPanes += 1
    defer { changesInPanes -= 1 }
    try await body()
  }
}
