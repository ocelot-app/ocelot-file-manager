import Foundation

/// An archive update in the status bar, with the same Cancel as a transfer.
extension OperationCenter {
  /// An update begins by itself, seconds after a save in another app, so it
  /// waits for a running operation; this is how often it looks.
  private static let slotPoll: Duration = .milliseconds(300)

  /// Nil when the user cancelled it; a failure is the caller's to report
  /// (it offers another place for the file).
  func runArchiveUpdate(title: String, _ work: @escaping ArchiveEdits.Work) async
    -> Result<ArchiveEntryMark, Error>?
  {
    while isRunning || undo.isReplaying {
      try? await Task.sleep(for: Self.slotPoll)
      if Task.isCancelled { return nil }
    }
    guard !Task.isCancelled else { return nil }
    return await runJob(named: title, total: 0, stopsWithCaller: true) { report in
      do {
        return .success(
          try work { fraction in
            report(0, fraction.formatted(.percent.precision(.fractionLength(0))))
          })
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        return Result<ArchiveEntryMark, Error>.failure(error)
      }
    }
  }
}
