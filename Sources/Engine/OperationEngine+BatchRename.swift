import Foundation

/// What a batch rename did: its Undo, what failed, and where each item is now.
public struct BatchRenameRecord: Sendable, Equatable {
  /// Every rename made, temporary names included, in the order made.
  public private(set) var renames: [FileOp] = []
  public var failures: [Rejection] = []
  public var cancelled = false
  /// Where each row's item is now, by row (its old URL when nothing happened).
  public private(set) var locations: [URL]

  public init(locations: [URL]) {
    self.locations = locations
  }

  public static var title: String { String(localized: "Batch Rename") }

  /// One Undo step for the whole batch; it walks the renames backwards, so
  /// a swap's temporary name is free again when the last part comes back.
  public var undoOperation: FileOp? {
    renames.isEmpty ? nil : .composite(title: Self.title, renames)
  }

  mutating func didRename(row: Int, from: URL, to: URL) {
    renames.append(.renamed(from: from, to: to))
    locations[row] = to
  }
}

extension OperationEngine {
  /// Carries out a plan's renames in its order. A rename that fails (the
  /// item vanished, the name was taken meanwhile) is reported and the rest
  /// continue. Cancel is honoured between groups only, so a swap never
  /// stops halfway with an item under its temporary name.
  public func execute(
    _ plan: BatchRenamePlan, progress: @escaping @Sendable (OperationProgress) -> Void
  ) async -> BatchRenameRecord {
    var run = BatchRenameRun(plan: plan, progress: progress)
    for group in plan.groups {
      if Task.isCancelled {
        run.record.cancelled = true
        break
      }
      for step in group { run.perform(step) }
    }
    return run.record
  }
}

private struct BatchRenameRun {
  let plan: BatchRenamePlan
  let progress: @Sendable (OperationProgress) -> Void
  let operations = FileOperations()
  var record: BatchRenameRecord
  private var done = 0
  private let total: Int
  /// Rows reported already: one reason per item is enough.
  private var failedRows: Set<Int> = []

  init(plan: BatchRenamePlan, progress: @escaping @Sendable (OperationProgress) -> Void) {
    self.plan = plan
    self.progress = progress
    self.record = BatchRenameRecord(locations: plan.rows.map(\.item.url))
    self.total = plan.groups.reduce(0) { $0 + $1.filter { !$0.isTemporary }.count }
  }

  mutating func perform(_ step: BatchRenameStep) {
    let name = plan.rows[step.row].item.name
    if !step.isTemporary {
      progress(OperationProgress(done: done, total: total, currentName: name))
    }
    let source = record.locations[step.row]
    do {
      let renamed = try operations.rename(source, to: step.name)
      record.didRename(row: step.row, from: source, to: renamed)
    } catch {
      fail(step.row, reason: Self.reason(for: error))
      if !step.isTemporary { putBack(step.row) }
    }
    if !step.isTemporary {
      done += 1
      progress(OperationProgress(done: done, total: total, currentName: name))
    }
  }

  /// An item whose last step failed while it held a temporary name gets its
  /// old name back where that is still free (the item meant to take it
  /// failed too); otherwise it stays under the temporary name, which still
  /// shows the old one, and Undo brings it back.
  private mutating func putBack(_ row: Int) {
    let item = plan.rows[row].item
    let source = record.locations[row]
    guard source != item.url else { return }
    do {
      let restored = try operations.rename(source, to: item.name)
      record.didRename(row: row, from: source, to: restored)
    } catch {
      let reason = Self.reason(for: error)
      record.failures.append(
        Rejection(
          source: source,
          reason: String(localized: "It keeps its temporary name: \(reason)")))
    }
  }

  private mutating func fail(_ row: Int, reason: String) {
    guard failedRows.insert(row).inserted else { return }
    record.failures.append(Rejection(source: plan.rows[row].item.url, reason: reason))
  }

  private static func reason(for error: Error) -> String {
    if let fileError = error as? FileOperationError { return FileOperations.reason(for: fileError) }
    return (error as NSError).localizedDescription
  }
}
