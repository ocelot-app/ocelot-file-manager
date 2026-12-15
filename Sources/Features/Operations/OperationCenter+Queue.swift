import Foundation

/// A copy or move waiting for the running operation to finish.
struct WaitingTransfer: Identifiable {
  let id = UUID()
  let title: String
  /// Claimed while it waits, so the same items cannot be moved twice.
  let moveSources: Set<String>
  /// True: the slot is this transfer's now. False: Cancel All took it out of line.
  let resume: CheckedContinuation<Bool, Never>
}

/// The operation slot and the line in front of it. Transfers queue: their
/// conflict scan runs when their turn comes, against the folder as the
/// earlier ones left it. Batch Rename and jobs need the slot free (they
/// follow a sheet the user just answered) and are refused otherwise. The
/// slot passes straight from one transfer to the next without being freed
/// in between, so nothing can slip in ahead of the line or beside it.
extension OperationCenter {
  /// A held ⌘V repeats: the line stays short enough to read and to cancel.
  static let maxWaiting = 8

  /// Whether a copy or move asked for now would run or wait (not be refused).
  var canQueueTransfer: Bool { !undo.isReplaying && waiting.count < Self.maxWaiting }

  /// The same for a transfer into `destination`: one to a server runs as a
  /// job, which needs the slot free.
  func acceptsTransfer(into destination: URL) -> Bool {
    RemoteURL.isRemote(destination) ? !isRunning && !undo.isReplaying : canQueueTransfer
  }

  /// Takes the slot for a transfer, waiting in line while it is taken. The
  /// move sources it claimed, to hand back to `leave`; nil when refused or
  /// taken out of line.
  func enterTransfer(_ kind: OperationKind, sources: [URL]) async -> Set<String>? {
    let moves: Set<String> = kind == .move ? Set(sources.map(\.path)) : []
    guard !undo.isReplaying else {
      refuse(kind.title)
      return nil
    }
    guard moves.isDisjoint(with: claimedMoveSources) else {
      FeedbackService.beep()
      alertMessage = String(localized: "\(kind.title): these items are already being moved.")
      return nil
    }
    guard isRunning else {
      isRunning = true
      claimedMoveSources.formUnion(moves)
      return moves
    }
    guard waiting.count < Self.maxWaiting else {
      FeedbackService.beep()
      alertMessage = String(
        localized: "\(kind.title) was not started: too many operations are waiting already.")
      return nil
    }
    claimedMoveSources.formUnion(moves)
    let title = kind.title
    let admitted = await withCheckedContinuation { continuation in
      waiting.append(WaitingTransfer(title: title, moveSources: moves, resume: continuation))
    }
    return admitted ? moves : nil  // taken out of line: Cancel All gave its claims back
  }

  /// Takes the slot only if it is free and nobody waits for it: Batch
  /// Rename and jobs. Refused audibly otherwise, never dropped in silence.
  /// `forUndo`: the undo that is replaying asks for the slot itself.
  func enterExclusive(_ title: String, forUndo: Bool = false) -> Bool {
    guard !isRunning, forUndo || !undo.isReplaying else {
      refuse(title)
      return false
    }
    isRunning = true
    return true
  }

  /// The running operation is done: its claims go back, and the slot passes
  /// to the first in line, or is freed when nobody waits.
  func leave(releasing moves: Set<String>) {
    claimedMoveSources.subtract(moves)
    guard !waiting.isEmpty else {
      isRunning = false
      return
    }
    waiting.removeFirst().resume.resume(returning: true)  // `isRunning` stays true
  }

  /// Cancel All: the running operation is cancelled and every waiting one
  /// leaves the line without having touched a file.
  func cancelAll() {
    let line = waiting
    waiting = []
    for transfer in line {
      claimedMoveSources.subtract(transfer.moveSources)
      transfer.resume.resume(returning: false)
    }
    cancel()
  }

  private func refuse(_ title: String) {
    FeedbackService.beep()
    alertMessage = String(
      localized:
        "\(title) did not start: another operation is still running. Try again when it finishes.")
  }
}
