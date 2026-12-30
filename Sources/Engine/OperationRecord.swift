import Foundation

public struct OperationProgress: Sendable, Equatable {
  public let done: Int
  public let total: Int
  public let currentName: String
  /// Bytes of the current file written so far, and its size: a big file
  /// moves the bar while it copies, not only when it is done. Zero when the
  /// item reports none (folders, clones, moves on one volume, small files).
  public var fileBytesDone: Int64 = 0
  public var fileBytes: Int64 = 0

  /// Items done, plus the share of the one being copied.
  public var fraction: Double {
    guard total > 0 else { return 0 }
    return min(1, (Double(done) + fileFraction) / Double(total))
  }

  public var fileFraction: Double {
    fileBytes > 0 ? min(1, Double(fileBytesDone) / Double(fileBytes)) : 0
  }
}

/// Everything a finished (or cancelled) operation did, as URLs, for undo.
/// The lists say what happened by kind (reloads, reports); the journal says
/// in which order, and Undo walks it backwards — the only order that is
/// right when one step frees the place another needs (a file moved out of a
/// folder that Replace then trashed, a replaced item whose name the arriving
/// one took).
public struct CompletedRecord: Sendable, Equatable {
  public var kind: OperationKind
  public private(set) var created: [CreatedRecord] = []
  public private(set) var moved: [MoveRecord] = []
  /// Items trashed to make room (Replace).
  public private(set) var trashed: [TrashRecord] = []
  /// Source folders that a merge-move emptied and removed.
  public private(set) var emptiedSources: [EmptiedFolder] = []
  /// The ones that could not be made again, so they went to the Trash.
  public private(set) var trashedSources: [TrashRecord] = []
  public var skipped: [URL] = []
  public var failures: [Rejection] = []
  /// Replaces not done: the item there is on a volume without a Trash.
  /// Untouched, both of them; the caller asks before deleting permanently.
  public var awaitingPermanentReplace: [Conflict] = []
  public var cancelled = false
  /// Every change in the order it was made, runs of one kind merged.
  public private(set) var journal: [FileOp] = []

  public init(kind: OperationKind) {
    self.kind = kind
  }

  mutating func didTrash(_ records: [TrashRecord], emptiedSource: Bool = false) {
    guard !records.isEmpty else { return }
    if emptiedSource { trashedSources += records } else { trashed += records }
    append(.trash(records))
  }

  mutating func didRemove(_ emptied: EmptiedFolder) {
    emptiedSources.append(emptied)
    append(.emptiedFolders([emptied]))
  }

  mutating func didMove(_ record: MoveRecord) {
    moved.append(record)
    append(.move([record]))
  }

  mutating func didCreate(_ record: CreatedRecord) {
    created.append(record)
    append(.copy(created: [record]))
  }

  /// A cross-volume move finished: the copy it made is the moved item now.
  mutating func copyBecameMove(_ record: MoveRecord) {
    forgetCreated(at: record.to)
    didMove(record)
  }

  /// The item at `url` is not this run's to undo any more: discarded, or
  /// recorded again under the name it took.
  mutating func forgetCreated(at url: URL) {
    created.removeAll { $0.url == url }
    journal = journal.compactMap { op in
      guard case .copy(let made) = op else { return op }
      let kept = made.filter { $0.url != url }
      return kept.isEmpty ? nil : .copy(created: kept)
    }
  }

  /// A Replace that did not happen put its item back from the Trash.
  mutating func forgetTrashed(_ records: [TrashRecord]) {
    trashed.removeAll(where: records.contains)
    journal = journal.compactMap { op in
      guard case .trash(let made) = op else { return op }
      let kept = made.filter { !records.contains($0) }
      return kept.isEmpty ? nil : .trash(kept)
    }
  }

  private mutating func append(_ op: FileOp) {
    switch (journal.last, op) {
    case (.trash(let earlier)?, .trash(let more)):
      journal[journal.count - 1] = .trash(earlier + more)
    case (.move(let earlier)?, .move(let more)):
      journal[journal.count - 1] = .move(earlier + more)
    case (.emptiedFolders(let earlier)?, .emptiedFolders(let more)):
      journal[journal.count - 1] = .emptiedFolders(earlier + more)
    case (.copy(let earlier)?, .copy(let more)):
      journal[journal.count - 1] = .copy(created: earlier + more)
    default:
      journal.append(op)
    }
  }

  /// The journal as one undoable op (undo applies a composite's parts in reverse).
  public var undoOperation: FileOp? {
    guard let first = journal.first else { return nil }
    return journal.count == 1 ? first : .composite(title: kind.title, journal)
  }
}

public enum OperationEngineError: Error, Equatable, LocalizedError {
  /// `mergePolicy` must be skip/replace/keepBoth — files do not merge.
  case invalidMergePolicy
  /// The item to replace holds the one arriving (A/B/B into A, where A/B is
  /// its parent): trashing it would trash the arriving item with it.
  case replacedItemHoldsSource(name: String)
  /// The item to replace is no longer the one the conflict sheet showed:
  /// replaced or rewritten while the user decided.
  case replacedItemChanged(name: String)
  /// Nothing to replace any more: deleted meanwhile, or its disk went away.
  case replacedItemGone(name: String)
  /// The item to transfer is no longer the one planned (an earlier step put
  /// another item at its path, or it changed meanwhile).
  case sourceChanged(name: String)
  /// The item to transfer is not there any more, and why.
  case sourceAbsent(ItemAbsence)
  case destinationAbsent(ItemAbsence)
  /// Another folder stands at the destination's path than the one planned for.
  case destinationChanged

  public var errorDescription: String? {
    switch self {
    case .invalidMergePolicy: return String(localized: "Only folders can be merged.")
    case .replacedItemHoldsSource(let name):
      return String(
        localized:
          "“\(NameDirection.isolated(name))” can’t be replaced: the item being transferred is inside it."
      )
    case .replacedItemChanged(let name):
      return String(
        localized:
          "“\(NameDirection.isolated(name))” changed after the operation was planned, so it was not replaced."
      )
    case .replacedItemGone(let name):
      return String(localized: "“\(NameDirection.isolated(name))” is no longer available.")
    case .sourceAbsent(let absence): return absence.reason
    case .destinationAbsent(let absence): return absence.destinationReason
    case .destinationChanged:
      return String(
        localized:
          "The destination folder was replaced after the operation was planned, so this item was not transferred."
      )
    case .sourceChanged(let name):
      return String(
        localized:
          "“\(NameDirection.isolated(name))” changed after the operation was planned, so it was not transferred."
      )
    }
  }
}

extension OperationEngineError {
  /// Why the item at `url` is not the one planned: not there, or another.
  static func source(at url: URL) -> OperationEngineError {
    ItemAbsence.of(url).map(OperationEngineError.sourceAbsent)
      ?? .sourceChanged(name: url.lastPathComponent)
  }

  static func destination(at url: URL) -> OperationEngineError {
    ItemAbsence.of(url).map(OperationEngineError.destinationAbsent) ?? .destinationChanged
  }

  static func replacedItem(at url: URL) -> OperationEngineError {
    let name = url.lastPathComponent
    return ItemAbsence.of(url) == nil
      ? .replacedItemChanged(name: name) : .replacedItemGone(name: name)
  }
}
