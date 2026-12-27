import Foundation
import Observation

/// Pending decision for the conflict sheet. The UI decides, then calls back;
/// only the first decision counts (two windows may both show the sheet).
struct PendingOperation: Identifiable {
  let id = UUID()
  let plan: OperationPlan
  private let gate = OneShotGate()
  private let callback: (Decision) -> Void

  init(plan: OperationPlan, decide: @escaping (Decision) -> Void) {
    self.plan = plan
    self.callback = decide
  }

  func decide(_ decision: Decision) {
    guard gate.claim() else { return }
    callback(decision)
  }

  enum Decision {
    case proceed(resolutions: [Conflict.ID: Resolution], mergePolicy: Resolution)
    case cancel
  }
}

/// Replace on a volume without a Trash: the item there would be gone for
/// good, so the user is asked once for all such items of the run.
struct PermanentReplaceQuestion: Identifiable {
  let id = UUID()
  let names: [String]
  private let gate = OneShotGate()
  private let callback: (Bool) -> Void

  init(names: [String], answer: @escaping (Bool) -> Void) {
    self.names = names
    self.callback = answer
  }

  func answer(_ replace: Bool) {
    guard gate.claim() else { return }
    callback(replace)
  }

  var message: String {
    if names.count == 1, let name = names.first {
      return String(
        localized:
          "“\(NameDirection.isolated(name))” is on a volume without a Trash. Replace it anyway? The item there will be deleted permanently."
      )
    }
    return String(
      localized:
        "\(names.count) items are on a volume without a Trash. Replace them anyway? The items there will be deleted permanently."
    )
  }
}

/// One operation at a time: scan → (sheet) → execute → undo → reload.
/// A copy or move asked for meanwhile waits its turn (OperationCenter+Queue);
/// other operations are refused while the slot is taken.
/// Progress callbacks hop to the main actor here, never inside the Engine.
@MainActor
@Observable
final class OperationCenter {
  /// The slot: an operation runs, or is about to (passed on to the next in
  /// line). Invariant: `waiting` is empty whenever this is false. Set by
  /// `OperationCenter+Queue`, like `waiting`.
  var isRunning = false
  /// Copies and moves in line behind the running operation, first come first served.
  var waiting: [WaitingTransfer] = []
  /// Paths a running or waiting move takes away: a second move of one of
  /// them would only find it gone.
  @ObservationIgnored var claimedMoveSources: Set<String> = []
  private(set) var progress = OperationProgress(done: 0, total: 0, currentName: "")
  /// Stamps progress updates with the run they belong to.
  @ObservationIgnored private(set) var runGeneration = 0
  private(set) var runningTitle = ""
  var pending: PendingOperation?
  var pendingPermanentReplace: PermanentReplaceQuestion?
  /// What the alert says when an operation was refused or failed.
  var alertMessage: String?
  /// How much room a destination has; tests swap in their own answers.
  var volumeSpace = VolumeSpace.system
  /// Directories whose listings changed — wired by the App to pane reloads.
  var onDidChange: ((Set<URL>) -> Void)?
  /// An operation is starting — background disk work (folder sizes) yields.
  var onStart: (() -> Void)?

  private let scanner = ConflictScanner()
  private let engine = OperationEngine()
  let undo: AppUndo
  /// Cancels the running task itself: cancelling a wrapper that merely awaits
  /// it would not reach the engine's `Task.isCancelled` checks.
  private var cancelRunning: (() -> Void)?

  init(undo: AppUndo) {
    self.undo = undo
    undo.otherWorkRunning = { [weak self] in self?.isRunning ?? false }
    undo.runTransfer = { [weak self] title, work in await self?.runUndoTransfer(title, work) }
  }

  /// What quitting now would cut short, nil when nothing runs: the process
  /// ends within seconds, so a copy stops with a part of its items in
  /// place, and nothing says later that the result is not whole.
  var quitWarning: String? {
    guard isRunning || undo.isReplaying else { return nil }
    return String(
      localized:
        "A file operation is still running. If you quit now, it stops, and its result stays incomplete. Operations that wait in line do not start."
    )
  }

  var progressText: String {
    guard isRunning else { return "" }
    if progress.total == 0 {
      return progress.currentName.isEmpty
        ? runningTitle : String(localized: "\(runningTitle): \(progress.currentName)")
    }
    let items = String(
      localized: "\(runningTitle) \(progress.done) of \(progress.total): \(progress.currentName)")
    guard progress.fileBytes > 0, progress.fileBytesDone > 0 else { return items }
    // A file still growing while it copies must not read "45 GB of 40 GB".
    let copied = Formatters.byteCount(min(progress.fileBytesDone, progress.fileBytes))
    let size = Formatters.byteCount(progress.fileBytes)
    return String(localized: "\(items) (\(copied) of \(size))")
  }

  func cancel() { cancelRunning?() }

  /// The conflict sheet went away without a button (window closed, binding
  /// written nil): the waiting `run` must still get its answer, or `isRunning`
  /// stays true and every later operation is refused.
  func dismissPending() {
    pending?.decide(.cancel)
    pending = nil
  }

  /// The same for the permanent-replace question: no answer is No.
  func answerPermanentReplace(_ replace: Bool) {
    pendingPermanentReplace?.answer(replace)
    pendingPermanentReplace = nil
  }

  /// Entry point for paste and drops. Returns when the operation finished.
  /// `undoPrelude` is what made the operation possible (unlocking locked
  /// items): it undoes together with the transfer.
  func run(kind: OperationKind, sources: [URL], destination: URL, undoPrelude: FileOp? = nil) async
    -> CompletedRecord?
  {
    guard let claimed = await enterTransfer(kind, sources: sources) else { return nil }
    defer { leave(releasing: claimed) }
    runGeneration &+= 1
    onStart?()
    runningTitle = kind == .copy ? String(localized: "Copying") : String(localized: "Moving")
    progress = OperationProgress(done: 0, total: 0, currentName: "")

    let scanner = self.scanner
    let plan = await Task.detached(priority: .userInitiated) {
      scanner.scan(kind: kind, sources: sources, destination: destination)
    }.value

    var resolutions: [Conflict.ID: Resolution] = [:]
    var mergePolicy: Resolution = .skip
    if !plan.conflicts.isEmpty {
      guard case .proceed(let chosen, let policy) = await ask(plan) else { return nil }
      resolutions = chosen
      mergePolicy = policy
    } else if !plan.rejected.isEmpty {
      alertMessage = Self.describe(rejected: plan.rejected)
    }
    guard !plan.isEmpty else { return nil }
    if let shortfall = await Self.spaceShortfall(plan, resolutions: resolutions, space: volumeSpace)
    {
      alertMessage = shortfall.message
      return nil
    }
    do {
      let record = try await execute(plan, resolutions: resolutions, mergePolicy: mergePolicy)
      // Asked before the report: one alert at a time.
      let waiting = record.cancelled ? [] : record.awaitingPermanentReplace
      let agreed = waiting.isEmpty ? false : await askToReplaceWithoutTrash(waiting)
      finished(record, of: plan, kind: kind, undoPrelude: undoPrelude)
      if agreed { try await replaceWithoutTrash(waiting, of: plan) }
      return record
    } catch {
      alertMessage = String(localized: "\(kind.title) failed: \(ErrorText.message(for: error))")
      onDidChange?([plan.destination])
      return nil
    }
  }

  /// Nil when the destination has room for what the plan writes, or does
  /// not say how much it has. Asked after the conflicts were answered: a
  /// skipped item writes nothing.
  private static func spaceShortfall(
    _ plan: OperationPlan, resolutions: [Conflict.ID: Resolution], space: VolumeSpace
  ) async -> SpaceShortfall? {
    await Task.detached(priority: .userInitiated) {
      let need = SpaceCheck.need(
        of: plan, resolutions: resolutions, destinationClones: space.clones(plan.destination))
      return SpaceCheck.shortfall(of: need, onVolumeOf: plan.destination, space: space)
    }.value
  }

  /// The Replaces the run held back because their items have no Trash: one
  /// question for all of them.
  private func askToReplaceWithoutTrash(_ conflicts: [Conflict]) async -> Bool {
    let names = conflicts.map { $0.destination.lastPathComponent }
    return await withCheckedContinuation { continuation in
      pendingPermanentReplace = PermanentReplaceQuestion(names: names) { replace in
        continuation.resume(returning: replace)
      }
    }
  }

  /// Runs them again with permanent deletion, as an Undo step of their own.
  /// The engine checks again that each item is still the one the sheet showed.
  private func replaceWithoutTrash(_ conflicts: [Conflict], of plan: OperationPlan) async throws {
    let retry = plan.replacing(conflicts)
    let resolutions = Dictionary(
      conflicts.map { ($0.id, Resolution.replace) }, uniquingKeysWith: { first, _ in first })
    let record = try await execute(
      retry, resolutions: resolutions, mergePolicy: .skip, replacesWithoutTrash: true)
    finished(record, of: retry, kind: plan.kind, undoPrelude: nil, addsToReport: true)
  }

  /// Off the main actor; Cancel in the status bar cancels this task.
  private func execute(
    _ plan: OperationPlan, resolutions: [Conflict.ID: Resolution],
    mergePolicy: Resolution, replacesWithoutTrash: Bool = false
  ) async throws -> CompletedRecord {
    let engine = self.engine
    let center = self
    let generation = runGeneration
    let work = Task.detached(priority: .userInitiated) { () throws -> CompletedRecord in
      try await engine.execute(
        plan: plan, resolutions: resolutions, mergePolicy: mergePolicy,
        replacesWithoutTrash: replacesWithoutTrash
      ) { update in
        // Hops land late; one from a finished run must not show over the next.
        Task { @MainActor in
          guard center.runGeneration == generation else { return }
          center.progress = update
        }
      }
    }
    cancelRunning = { work.cancel() }
    defer { cancelRunning = nil }
    return try await work.value
  }

  /// Undo, reloads of every folder that changed, and the report of what did not happen.
  private func finished(
    _ record: CompletedRecord, of plan: OperationPlan, kind: OperationKind, undoPrelude: FileOp?,
    addsToReport: Bool = false
  ) {
    if let op = record.undoOperation {
      undo.register(PaneModel.compose(undoPrelude, op, title: kind.title))
    } else if let undoPrelude {
      undo.register(undoPrelude)  // everything was skipped, but the unlocking happened
    }
    var dirs = Set<URL>([plan.destination])
    dirs.formUnion(record.moved.map { $0.from.deletingLastPathComponent() })
    dirs.formUnion(
      (record.trashed + record.trashedSources).map { $0.original.deletingLastPathComponent() })
    dirs.formUnion(record.emptiedSources.map { $0.url.deletingLastPathComponent() })
    onDidChange?(dirs)
    if !record.failures.isEmpty || !plan.rejected.isEmpty {
      let report = Self.describe(rejected: plan.rejected + record.failures)
      // A second pass (Replace without a Trash) adds to the first one's report.
      if addsToReport, let earlier = alertMessage {
        alertMessage = "\(earlier)\n\n\(report)"
      } else {
        alertMessage = report
      }
    }
  }

  /// A batch rename: progress and Cancel in the status bar, one Undo step
  /// (with `undoPrelude`, the unlocking that made it possible), the report
  /// of what failed. Nil when it was refused (another operation running).
  func runBatchRename(_ plan: BatchRenamePlan, undoPrelude: FileOp? = nil) async
    -> BatchRenameRecord?
  {
    let title = BatchRenameRecord.title
    guard enterExclusive(title) else { return nil }
    defer { leave(releasing: []) }
    runGeneration &+= 1
    onStart?()
    runningTitle = String(localized: "Renaming")
    progress = OperationProgress(done: 0, total: plan.changedCount, currentName: "")
    let engine = self.engine
    let center = self
    let generation = runGeneration
    let work = Task.detached(priority: .userInitiated) {
      await engine.execute(plan) { update in
        Task { @MainActor in
          guard center.runGeneration == generation else { return }
          center.progress = update
        }
      }
    }
    cancelRunning = { work.cancel() }
    defer { cancelRunning = nil }
    let record = await work.value
    if let op = record.undoOperation {
      undo.register(PaneModel.compose(undoPrelude, op, title: title))
    } else if let undoPrelude {
      undo.register(undoPrelude)  // nothing was renamed, but the unlocking happened
    }
    onDidChange?(Set(plan.rows.map { $0.item.url.deletingLastPathComponent() }))
    if !record.failures.isEmpty {
      alertMessage = String(
        localized: "Some items were not renamed:\n\(Rejection.summaryLines(record.failures))")
    }
    return record
  }

  /// An undo or redo that copies to another volume: the slot, the bar with
  /// the bytes of the file in progress, and Cancel, as a transfer has. Its
  /// error goes back to AppUndo, which books what was done; nil: refused.
  func runUndoTransfer(
    _ title: String,
    _ work:
      @escaping @Sendable (_ progress: @escaping @Sendable (OperationProgress) -> Void)
      throws -> FileOp
  ) async -> Result<FileOp, Error>? {
    guard enterExclusive(title, forUndo: true) else { return nil }
    defer { leave(releasing: []) }
    runGeneration &+= 1
    onStart?()
    runningTitle = title
    progress = OperationProgress(done: 0, total: 0, currentName: "")
    let center = self
    let generation = runGeneration
    let job = Task.detached(priority: .userInitiated) {
      Result {
        try work { update in
          // Hops land late; one from a finished undo must not show over the next operation.
          Task { @MainActor in
            guard center.runGeneration == generation else { return }
            center.progress = update
          }
        }
      }
    }
    cancelRunning = { job.cancel() }
    defer { cancelRunning = nil }
    return await job.value
  }

  /// After a `runJob` that changed files (an upload, a module's sync): its
  /// Undo step, if any, and the same reloads and size updates a transfer gets.
  func jobChangedFiles(in directories: Set<URL>, undo op: FileOp? = nil) {
    if let op { undo.register(op) }
    onDidChange?(directories)
  }

  /// A long job that is not a transfer ("Apply to enclosed items", an upload):
  /// same status bar, same Cancel; the caller registers its own undo. `work`
  /// runs off the main actor and reports (done, current name) as it goes.
  func runJob<T: Sendable>(
    title resource: LocalizedStringResource, total: Int,
    _ work:
      @escaping @Sendable (_ report: @escaping @Sendable (Int, String) -> Void) async throws -> T
  ) async -> T? {
    await runJob(named: String(localized: resource), total: total, work)
  }

  /// The same for a title that names something (an archive): the caller
  /// built it, already in the user's language. `stopsWithCaller`: the job
  /// ends when the task that waits for it is cancelled, as it does by Cancel.
  func runJob<T: Sendable>(
    named title: String, total: Int, stopsWithCaller: Bool = false,
    _ work:
      @escaping @Sendable (_ report: @escaping @Sendable (Int, String) -> Void) async throws -> T
  ) async -> T? {
    guard enterExclusive(title) else { return nil }
    defer { leave(releasing: []) }
    runGeneration &+= 1
    onStart?()
    runningTitle = title
    progress = OperationProgress(done: 0, total: total, currentName: "")
    let center = self
    let generation = runGeneration
    let job = Task.detached(priority: .userInitiated) { () throws -> T in
      try await work { done, name in
        // Hops land late; one from a finished job must not show over the next operation.
        Task { @MainActor in
          guard center.runGeneration == generation else { return }
          center.progress = OperationProgress(done: done, total: total, currentName: name)
        }
      }
    }
    cancelRunning = { job.cancel() }
    defer { cancelRunning = nil }
    do {
      return try await withTaskCancellationHandler {
        try await job.value
      } onCancel: {
        if stopsWithCaller { job.cancel() }
      }
    } catch is CancellationError {
      return nil  // the user pressed Cancel: nothing to report
    } catch {
      alertMessage = String(localized: "\(title) failed: \(ErrorText.message(for: error))")
      return nil
    }
  }

  private func ask(_ plan: OperationPlan) async -> PendingOperation.Decision {
    await withCheckedContinuation { continuation in
      pending = PendingOperation(plan: plan) { decision in
        continuation.resume(returning: decision)
      }
    }
  }

  static func describe(rejected: [Rejection]) -> String {
    String(localized: "Some items were not transferred:\n\(Rejection.summaryLines(rejected))")
  }
}
