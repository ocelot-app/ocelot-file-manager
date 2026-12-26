import Foundation

/// Executes an OperationPlan. All prompts happened before; this never asks.
/// Checks cancellation between items and returns the partial record on cancel.
public struct OperationEngine: Sendable {
  private let fileOperations = FileOperations()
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
      run(step, state: &state)
    }
    for conflict in plan.conflicts {
      if Task.isCancelled { return state.finishCancelled() }
      let resolution = resolutions[conflict.id] ?? .skip
      let stopped = resolve(
        conflict, as: resolution, plan: plan, mergePolicy: mergePolicy, state: &state)
      if stopped { return state.record }
    }
    return state.record
  }

  // MARK: Transfers

  /// A step without a clash: refused when the source changed since the scan.
  private func run(_ step: TransferStep, state: inout RunState) {
    guard step.sourceFingerprint?.stillSameEntry(at: step.source) ?? true else {
      let name = step.source.lastPathComponent
      state.fail(step.source, OperationEngineError.sourceChanged(name: name))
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
      let name = conflict.source.lastPathComponent
      state.fail(conflict.source, OperationEngineError.sourceChanged(name: name))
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

  /// Trashes the existing item (undoable), then moves or copies the source in.
  private func replace(_ conflict: Conflict, state: inout RunState) {
    guard !FSIdentity.holds(conflict.destination, conflict.source) else {
      state.fail(conflict.source, OperationEngineError.replacedItemHoldsSource(name: conflict.name))
      return
    }
    // Only what the sheet showed is destroyed: the item at that path now
    // must be the one fingerprinted at scan time.
    guard conflict.existingFingerprint?.stillMatches(conflict.destination) ?? true else {
      state.fail(conflict.source, OperationEngineError.replacedItemChanged(name: conflict.name))
      return
    }
    do {
      state.record.didTrash(try fileOperations.trash([conflict.destination]))
    } catch let error as FileOperationError where Self.isNoTrash(error) {
      guard state.replacesWithoutTrash else {
        state.awaitPermanentReplace(conflict)
        return
      }
      do {
        try fm.removeItem(at: conflict.destination)
      } catch {
        state.fail(conflict.source, error)
        return
      }
    } catch {
      state.fail(conflict.source, error)
      return
    }
    transfer(
      conflict.source, to: conflict.destination, isDirectory: conflict.incomingIsDirectory,
      sameVolume: conflict.sameVolume, state: &state)
  }

  private static func isNoTrash(_ error: FileOperationError) -> Bool {
    switch error {
    case .noTrashOnVolume, .untrashable: return true
    default: return false
    }
  }

  private func transfer(
    _ source: URL, to target: URL, isDirectory: Bool, sameVolume: Bool,
    state: inout RunState
  ) {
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
    }
  }

  /// Recursive copy so progress and cancellation work inside big folders.
  /// Packages and files copy atomically. The top-level target is recorded as
  /// created even when cancelled midway — undo then trashes the partial copy.
  func copyTree(_ source: URL, to target: URL, state: inout RunState) throws {
    let values = try source.resourceValues(forKeys: Self.copyKeys)
    let isPlainDir = (values.isDirectory ?? false) && !(values.isPackage ?? false)
    guard isPlainDir else {
      try state.copied?.note(source, isPackage: values.isPackage ?? false, copy: target)
      try copyLeaf(source, to: target, values: values, state: &state)
      state.record.didCreate(.of(target))
      state.advance()
      return
    }
    try copyFolder(source, to: target, isTopLevel: true, state: &state)
  }

  /// A folder is created empty, filled, and only then given its own
  /// attributes (tags, icon, comments, ACL, mode, dates): filling it would
  /// move its dates, and a read-only mode would keep the contents out.
  /// Only the top level is recorded as created: Undo trashes it whole.
  private func copyFolder(
    _ source: URL, to target: URL, isTopLevel: Bool, state: inout RunState
  ) throws {
    try state.copied?.note(source, isPackage: false, copy: target)
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    if isTopLevel { state.record.didCreate(.of(target)) }
    state.advance()
    try copyChildren(of: source, into: target, state: &state)
    guard !state.record.cancelled else { return }
    do {
      try copier.copyFolderAttributes(source, to: target)
    } catch {
      let reason = (error as NSError).localizedDescription
      state.report(
        source, String(localized: "Copied without some of the folder’s attributes: \(reason)"))
    }
  }

  private static let copyKeys: Set<URLResourceKey> = [
    .isDirectoryKey, .isPackageKey, .isRegularFileKey, .fileSizeKey,
  ]

  /// A file or link copies through FileCopier, which reports its bytes and
  /// stops on Cancel inside it. A package does too on its way to another
  /// volume; on its own volume it is cloned at once and needs no bar.
  private func copyLeaf(
    _ source: URL, to target: URL, values: URLResourceValues, state: inout RunState
  ) throws {
    if values.isPackage ?? false {
      if FSIdentity.sameVolume(source, target.deletingLastPathComponent()) {
        try fm.copyItem(at: source, to: target)
      } else {
        try copier.copyPackage(source, to: target, progress: state.packageReporter())
      }
      return
    }
    let size = (values.isRegularFile ?? false) ? Int64(values.fileSize ?? 0) : 0
    try copier.copy(
      source, to: target, size: size, progress: state.bytesReporter(fileSize: size))
  }

  /// A folder's entries under the folder's own path: FileManager hands back
  /// canonical URLs (`/private/var` for `/var`), and the records must name
  /// the paths the panes show, or Undo and reloads look elsewhere.
  private func entries(of folder: URL) throws -> [URL] {
    try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
      .map { entry in
        let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        return folder.appendingPathComponent(entry.lastPathComponent, isDirectory: isDir)
      }
  }

  private func copyChildren(of source: URL, into target: URL, state: inout RunState) throws {
    for child in try entries(of: source) {
      if Task.isCancelled {
        state.record.cancelled = true
        return
      }
      let childTarget = target.appendingPathComponent(child.lastPathComponent)
      let values = try child.resourceValues(forKeys: Self.copyKeys)
      state.begin(child.lastPathComponent)
      if (values.isDirectory ?? false) && !(values.isPackage ?? false) {
        try copyFolder(child, to: childTarget, isTopLevel: false, state: &state)
        if state.record.cancelled { return }
      } else {
        try state.copied?.note(child, isPackage: values.isPackage ?? false, copy: childTarget)
        try copyLeaf(child, to: childTarget, values: values, state: &state)
        state.advance()
      }
    }
  }

  // MARK: Merge

  /// Folder-into-folder: recurse, applying `policy` to inner file clashes.
  /// One child failing is recorded for that child; the others still transfer.
  /// Move+merge empties the source folder and trashes the leftover shell —
  /// only when every child left it: a skipped or failed child stays where
  /// the user expects it, not in the Trash inside the shell.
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
      if try isEmptyShell(source) {
        state.record.didTrash(try fileOperations.trash([source]), emptiedSource: true)
      }
    } catch {
      state.fail(source, error)
    }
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
      return
    }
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
    var policy = policy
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
      state.record.didTrash(try fileOperations.trash([target]))
      transfer(child, to: target, isDirectory: childIsDir, sameVolume: sameVolume, state: &state)
    case .keepBoth:
      let unique = KeepBothNamer.uniqueURL(for: target, in: destination, isDirectory: childIsDir) {
        FSIdentity.exists($0)
      }
      transfer(child, to: unique, isDirectory: childIsDir, sameVolume: sameVolume, state: &state)
    }
  }

  /// What the system leaves in a folder that is otherwise empty; nothing else
  /// (a skipped `.gitignore`, say) counts as nothing.
  static let shellNoise: Set<String> = [".DS_Store", ".localized", "Icon\r"]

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

    mutating func finishCancelled() -> CompletedRecord {
      record.cancelled = true
      return record
    }
  }
}
