import Foundation

/// Executes an OperationPlan. All prompts happened before; this never asks.
/// Checks cancellation between items and returns the partial record on cancel.
public struct OperationEngine: Sendable {
  let fileOperations = FileOperations()
  let copier: FileCopier
  var fm: FileManager { FileManager.default }

  public init(copier: FileCopier = FileCopier()) { self.copier = copier }

  /// `replacesWithoutTrash`: a Replace whose item cannot go to a Trash deletes
  /// it permanently. Off, such a Replace waits in `awaitingPermanentReplace`
  /// for the user's answer; the caller runs those again with it on.
  public func execute(
    plan: OperationPlan,
    resolutions: [Conflict.ID: Resolution],
    mergePolicy: Resolution,
    replacesWithoutTrash: Bool = false,
    progress: @escaping @Sendable (OperationProgress) -> Void
  ) async throws -> CompletedRecord {
    guard mergePolicy != .merge else { throw OperationEngineError.invalidMergePolicy }
    var state = RunState(kind: plan.kind, total: plan.totalItems, progress: progress)
    state.replacesWithoutTrash = replacesWithoutTrash

    for step in plan.steps {
      if Task.isCancelled { return state.finishCancelled() }
      guard destinationHolds(plan, for: step.source, state: &state) else { continue }
      run(step, state: &state)
    }
    for conflict in plan.conflicts {
      if Task.isCancelled { return state.finishCancelled() }
      let resolution = resolutions[conflict.id] ?? .skip
      guard resolution == .skip || destinationHolds(plan, for: conflict.source, state: &state)
      else { continue }
      let stopped = resolve(
        conflict, as: resolution, plan: plan, mergePolicy: mergePolicy, state: &state)
      if stopped { return state.record }
    }
    return state.record
  }

  /// False, with the failure recorded for `source`, when another folder
  /// stands at the destination's path now (or a link was put there): the
  /// user chose the folder, not whatever answers to its path later. Asked
  /// before each item, since a run can last as long as the question did.
  private func destinationHolds(
    _ plan: OperationPlan, for source: URL, state: inout RunState
  ) -> Bool {
    guard let planned = plan.destinationIdentity, !planned.isStill(at: plan.destination) else {
      return true
    }
    state.fail(source, OperationEngineError.destination(at: plan.destination))
    return false
  }

  // MARK: Transfers

  /// A step without a clash: refused when the source changed since the scan.
  private func run(_ step: TransferStep, state: inout RunState) {
    guard step.sourceFingerprint?.stillSameEntry(at: step.source) ?? true else {
      state.fail(step.source, OperationEngineError.source(at: step.source))
      return
    }
    let target =
      step.autoKeepBoth
      ? KeepBothNamer.uniqueURL(
        for: step.destination, in: step.destination.deletingLastPathComponent(),
        isDirectory: step.isDirectory
      ) { FSIdentity.exists($0) }
      : step.destination
    transfer(
      step.source, to: target, isDirectory: step.isDirectory, sameVolume: step.sameVolume,
      state: &state)
  }

  /// One clash, as the user resolved it. True when a merge was cancelled and
  /// the run stops there.
  private func resolve(
    _ conflict: Conflict, as resolution: Resolution, plan: OperationPlan, mergePolicy: Resolution,
    state: inout RunState
  ) -> Bool {
    guard
      resolution == .skip
        || conflict.sourceFingerprint?.stillSameEntry(at: conflict.source) ?? true
    else {
      state.fail(conflict.source, OperationEngineError.source(at: conflict.source))
      return false
    }
    switch resolution {
    case .skip:
      state.skip(
        conflict.source,
        count: ConflictScanner.itemCount(
          conflict.source, isDirectory: conflict.incomingIsDirectory,
          atomic: plan.kind == .move && conflict.sameVolume))
    case .replace:
      replace(conflict, state: &state)
    case .keepBoth:
      let target = KeepBothNamer.uniqueURL(
        for: conflict.destination, in: plan.destination,
        isDirectory: conflict.incomingIsDirectory
      ) { FSIdentity.exists($0) }
      transfer(
        conflict.source, to: target, isDirectory: conflict.incomingIsDirectory,
        sameVolume: conflict.sameVolume, state: &state)
    case .merge:
      guard conflict.bothDirectories else {
        state.fail(conflict.source, OperationEngineError.invalidMergePolicy)
        return false
      }
      merge(conflict.source, into: conflict.destination, policy: mergePolicy, state: &state)
      return state.record.cancelled
    }
    return false
  }

  /// True when the item arrived whole; a failure is recorded, a Cancel noted.
  @discardableResult
  func transfer(
    _ source: URL, to target: URL, isDirectory: Bool, sameVolume: Bool,
    state: inout RunState
  ) -> Bool {
    state.begin(source.lastPathComponent)
    do {
      switch state.kind {
      case .copy:
        try copyTree(source, to: target, state: &state)
      case .move where sameVolume:
        try fm.moveItem(at: source, to: target)
        state.record.didMove(MoveRecord.of(from: source, to: target))
        state.advance()
      case .move:
        try moveAcrossVolumes(source, to: target, state: &state)
      }
    } catch is CancellationError {
      state.record.cancelled = true  // Cancel inside a file: nothing failed
    } catch {
      state.fail(source, error)
      return false
    }
    return !state.record.cancelled
  }

  // MARK: Merge

  /// Folder-into-folder: recurse, applying `policy` to inner file clashes.
  /// One child failing is recorded for that child; the others still transfer.
  /// Move+merge empties the source folder and removes the leftover shell —
  /// only when every child left it: a skipped or failed child stays where
  /// the user expects it.
  private func merge(
    _ source: URL, into destination: URL, policy: Resolution, state: inout RunState
  ) {
    state.begin(source.lastPathComponent)
    state.advance()
    let leftBehindBefore = state.record.skipped.count + state.record.failures.count
    let children: [URL]
    do {
      children = try entries(of: source)
    } catch {
      state.fail(source, error)
      return
    }
    for child in children {
      if Task.isCancelled {
        state.record.cancelled = true
        return
      }
      if isBookkeeping(child) {
        state.advance()
        continue
      }
      do {
        try mergeChild(child, into: destination, policy: policy, state: &state)
      } catch {
        state.fail(child, error)
      }
      if state.record.cancelled { return }
    }
    guard state.kind == .move,
      state.record.skipped.count + state.record.failures.count == leftBehindBefore
    else { return }
    do {
      if try isEmptyShell(source) { try removeShell(source, state: &state) }
    } catch {
      state.fail(source, error)
    }
  }

  /// Removed outright: the user would not look for an empty folder in the
  /// Trash. Only one that Undo could not make again as it was goes there.
  private func removeShell(_ folder: URL, state: inout RunState) throws {
    guard let emptied = EmptiedFolder(remembering: folder) else {
      state.record.didTrash(try fileOperations.trash([folder]), emptiedSource: true)
      return
    }
    if try fileOperations.remove(emptied) { state.record.didRemove(emptied) }
  }

  private func mergeChild(
    _ child: URL, into destination: URL, policy: Resolution, state: inout RunState
  ) throws {
    let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    let childIsDir = (values.isDirectory ?? false) && !(values.isPackage ?? false)
    let target = destination.appendingPathComponent(
      child.lastPathComponent, isDirectory: childIsDir)
    let sameVolume = FSIdentity.sameVolume(child, destination)

    guard FSIdentity.exists(target) else {
      transfer(child, to: target, isDirectory: childIsDir, sameVolume: sameVolume, state: &state)
      state.placed.insert(target)
      return
    }
    // What this run brought is never replaced by another item of the run.
    var policy = policy
    if policy == .replace, state.placed.contains(target) { policy = .keepBoth }
    let existing = try target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    let existingIsDir = (existing.isDirectory ?? false) && !(existing.isPackage ?? false)
    if childIsDir && existingIsDir {
      merge(child, into: target, policy: policy, state: &state)
      return
    }
    // The policy is about "files that exist in both folders": a file meeting
    // a folder (or the reverse) is neither, and a folder is never trashed
    // under a policy the user set for files — both are kept.
    // Nor is a package that holds the child (a folder merged out of a
    // package into the folder above it): the Trash would take the child along.
    if policy == .replace, childIsDir != existingIsDir || FSIdentity.holds(target, child) {
      policy = .keepBoth
    }
    switch policy {
    case .skip, .merge:
      state.skip(
        child,
        count: ConflictScanner.itemCount(
          child, isDirectory: childIsDir,
          atomic: state.kind == .move && sameVolume))
    case .replace:
      let replacement = Replacement(
        source: child, existing: target, isDirectory: childIsDir, sameVolume: sameVolume,
        shown: nil)
      // A policy for a whole merge is no yes to deleting one item for good.
      guard install(replacement, state: &state) == .settled else {
        throw FileOperationError.untrashable(done: [], items: [target])
      }
      state.placed.insert(target)
    case .keepBoth:
      let unique = KeepBothNamer.uniqueURL(for: target, in: destination, isDirectory: childIsDir) {
        FSIdentity.exists($0)
      }
      transfer(child, to: unique, isDirectory: childIsDir, sameVolume: sameVolume, state: &state)
      state.placed.insert(unique)
    }
  }

  /// What the system leaves in a folder that is otherwise empty; nothing else
  /// (a skipped `.gitignore`, say) counts as nothing.
  static let shellNoise: Set<String> = [".DS_Store", ".localized", "Icon\r"]

  /// A file that describes the folder it is in (its look, its icon), so a
  /// merge neither brings it along nor asks about it: the folder that stays
  /// keeps its own, and the emptied one does not stay because of it.
  private func isBookkeeping(_ item: URL) -> Bool {
    guard Self.shellNoise.contains(item.lastPathComponent) else { return false }
    return FSIdentity.Fingerprint.of(item)?.isDirectory == false
  }

  /// A merged-away source folder may still hold `.DS_Store` and the like;
  /// such a folder counts as empty: those files are bookkeeping, not content.
  private func isEmptyShell(_ folder: URL) throws -> Bool {
    try fm.contentsOfDirectory(atPath: folder.path).allSatisfy(Self.shellNoise.contains)
  }

  // MARK: Progress bookkeeping

  struct RunState {
    let kind: OperationKind
    let total: Int
    let progress: @Sendable (OperationProgress) -> Void
    var record: CompletedRecord
    var replacesWithoutTrash = false
    /// Set while a move to another volume copies: what it read, so that
    /// only that is removed from the original afterwards.
    var copied: CopiedEntries?
    var placed = PlacedItems()
    private var done = 0
    private var current = ""

    init(kind: OperationKind, total: Int, progress: @escaping @Sendable (OperationProgress) -> Void)
    {
      self.kind = kind
      self.total = total
      self.progress = progress
      self.record = CompletedRecord(kind: kind)
    }

    mutating func begin(_ name: String) {
      current = name
      progress(OperationProgress(done: done, total: total, currentName: current))
    }

    /// For the file being copied: each report carries its bytes so far. It
    /// snapshots the counts, which do not change while one file copies.
    func bytesReporter(fileSize: Int64) -> @Sendable (Int64) -> Void {
      let report = packageReporter()
      return { copied in report(copied, fileSize) }
    }

    /// The same for a package: its bytes so far against all of its files'.
    func packageReporter() -> @Sendable (Int64, Int64) -> Void {
      let snapshot = OperationProgress(done: done, total: total, currentName: current)
      let progress = self.progress
      return { copied, size in
        var update = snapshot
        update.fileBytesDone = copied
        update.fileBytes = size
        progress(update)
      }
    }

    mutating func advance(by count: Int = 1) {
      done += count
      progress(OperationProgress(done: done, total: total, currentName: current))
    }

    mutating func skip(_ url: URL, count: Int) {
      record.skipped.append(url)
      advance(by: count)
    }

    /// Nothing done yet: the Replace needs a permanent deletion the user has not agreed to.
    mutating func awaitPermanentReplace(_ conflict: Conflict) {
      record.awaitingPermanentReplace.append(conflict)
      advance(
        by: ConflictScanner.itemCount(
          conflict.source, isDirectory: conflict.incomingIsDirectory,
          atomic: kind == .move && conflict.sameVolume))
    }

    mutating func fail(_ url: URL, _ error: Error) {
      let reason =
        (error as? FileOperationError).map(FileOperations.reason(for:))
        ?? (error as NSError).localizedDescription
      record.failures.append(Rejection(source: url, reason: reason))
      advance()
    }

    /// A failure to report on an item whose steps were already counted.
    mutating func report(_ url: URL, _ reason: String) {
      record.failures.append(Rejection(source: url, reason: reason))
    }

    /// A pipe, a socket or a device the copy passed over. In a move to
    /// another volume it stays in the original, with the folders that hold it.
    mutating func reportLeftOut(_ special: URL) {
      report(special, SpecialFile.NotCopied(name: special.lastPathComponent).localizedDescription)
      copied?.leftOutSpecialFile = true
    }

    mutating func finishCancelled() -> CompletedRecord {
      record.cancelled = true
      return record
    }
  }
}
