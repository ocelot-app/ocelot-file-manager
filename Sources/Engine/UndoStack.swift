import Foundation

/// A completed, undoable file operation. Holds URLs only — FileItems go stale.
public enum FileOp: Equatable, Sendable {
  /// `fingerprint`: the entry the rename left at `to` (nil on servers);
  /// Undo renames back only that entry. Build it with `renamed(from:to:)`.
  case rename(from: URL, to: URL, fingerprint: FSIdentity.Fingerprint? = nil)
  case trash([TrashRecord])
  case move([MoveRecord])
  case copy(created: [CreatedRecord])
  /// New items (a folder, a document, an archive, links); `title` names what
  /// made them ("New Folder", "Compress") for the Undo menu.
  case create(title: String, [CreatedRecord])
  /// Mode, flags, hidden extension or ACL changed; `title` names
  /// the edit ("Lock", "Permissions") for the Undo menu.
  case permissions(title: String, [PermissionRecord])
  /// The default app of a file or a type changed: `app` is what to put back.
  case defaultApp(title: String, type: String, app: URL)
  /// A custom icon changed: `state` is what to put back.
  case customIcon(title: String, url: URL, state: CustomIconState)
  /// Folders a merge emptied and removed; Undo makes them again.
  case emptiedFolders([EmptiedFolder])
  /// The same folders made again by Undo; Redo removes them.
  case remadeFolders([CreatedRecord])
  /// Several ops that undo together, in the stored order's REVERSE
  /// (e.g. [trash replaced, copy created] → undo removes copies, then restores).
  indirect case composite(title: String, [FileOp])

  /// A rename as done, with the entry it left at `to` when that is local.
  /// Reads the disk: call it off the main actor.
  public static func renamed(from: URL, to: URL) -> FileOp {
    .rename(from: from, to: to, fingerprint: to.isFileURL ? FSIdentity.Fingerprint.of(to) : nil)
  }

  public var title: String {
    switch self {
    case .rename: return String(localized: "Rename")
    case .trash: return String(localized: "Move to Trash")
    case .move, .emptiedFolders, .remadeFolders: return String(localized: "Move")
    case .copy: return String(localized: "Copy")
    case .create(let title, _), .permissions(let title, _), .composite(let title, _),
      .customIcon(let title, _, _),
      .defaultApp(let title, _, _):
      return title
    }
  }

  /// Directories whose listings changed; panes showing them reload.
  /// Nothing to apply: a step whose undo deleted every item outright.
  public var isEmpty: Bool {
    switch self {
    case .trash(let records): return records.isEmpty
    case .copy(let created), .create(_, let created), .remadeFolders(let created):
      return created.isEmpty
    case .emptiedFolders(let folders): return folders.isEmpty
    case .move(let records): return records.isEmpty
    case .permissions(_, let records): return records.isEmpty
    case .composite(_, let parts): return parts.allSatisfy(\.isEmpty)
    case .rename, .defaultApp, .customIcon: return false
    }
  }

  /// The created items an undo of this step moved to the Trash: the inverse's
  /// Trash records whose original is one of the step's created items.
  public func trashedCreated(by inverse: FileOp) -> [URL] {
    let created = Set(createdURLs)
    return inverse.trashRecords.map(\.original).filter(created.contains)
  }

  /// What this step made or copied.
  public var createdURLs: [URL] {
    switch self {
    case .copy(let created), .create(_, let created), .remadeFolders(let created):
      return created.map(\.url)
    case .composite(_, let parts): return parts.flatMap(\.createdURLs)
    default: return []
    }
  }

  private var trashRecords: [TrashRecord] {
    switch self {
    case .trash(let records): return records
    case .composite(_, let parts): return parts.flatMap(\.trashRecords)
    default: return []
    }
  }

  private var emptiedFolders: [EmptiedFolder] {
    switch self {
    case .emptiedFolders(let folders): return folders
    case .composite(_, let parts): return parts.flatMap(\.emptiedFolders)
    default: return []
    }
  }

  /// Where the items were that this step moved to the Trash or removed.
  public var removedPaths: Set<String> {
    let removed = trashRecords.map(\.original) + emptiedFolders.map(\.url)
    return Set(removed.map(\.standardizedFileURL.path))
  }

  /// The renames in this step, in order.
  public var renames: [(from: URL, to: URL)] {
    switch self {
    case .rename(let from, let to, _): return [(from, to)]
    case .composite(_, let parts): return parts.flatMap(\.renames)
    default: return []
    }
  }

  public var affectedDirectories: Set<URL> {
    var dirs = Set<URL>()
    func parent(_ url: URL) { dirs.insert(url.deletingLastPathComponent().standardizedFileURL) }
    switch self {
    case .rename(let from, let to, _):
      parent(from)
      parent(to)
    case .trash(let records):
      for record in records { parent(record.original) }
    case .move(let records):
      for record in records {
        parent(record.from)
        parent(record.to)
      }
    case .copy(let created), .create(_, let created), .remadeFolders(let created):
      for record in created { parent(record.url) }
    case .emptiedFolders(let folders):
      for folder in folders { parent(folder.url) }
    case .permissions(_, let records):
      for record in records { parent(record.url) }
    case .customIcon(_, let url, _): parent(url)
    case .defaultApp: break  // no listing changes
    case .composite(_, let parts):
      for part in parts { dirs.formUnion(part.affectedDirectories) }
    }
    return dirs
  }
}

/// Symmetric undo: applying the inverse of an op yields the op that undoes *it*.
/// rename a→b ⇄ rename b→a; trash ⇄ restore (copy-like "created"); move ⇄ move back.
public struct UndoStack: Sendable, Equatable {
  public private(set) var undoOps: [FileOp] = []
  public private(set) var redoOps: [FileOp] = []

  public init() {}

  public var canUndo: Bool { !undoOps.isEmpty }
  public var canRedo: Bool { !redoOps.isEmpty }
  public var undoTitle: String? { undoOps.last?.title }
  public var redoTitle: String? { redoOps.last?.title }

  public mutating func push(_ op: FileOp) {
    undoOps.append(op)
    redoOps.removeAll()
  }

  /// Performs the inverse of the latest op. Returns the op that was undone.
  /// A partial undo is booked (`didPartlyUndo`) before its error is rethrown.
  @discardableResult
  public mutating func undo(using operations: FileOperations) throws -> FileOp {
    guard let op = undoOps.last else { throw UndoError.nothingToUndo }
    do {
      didUndo(op, inverse: try Self.applyInverse(of: op, using: operations))
    } catch UndoError.partial(let inverse, let remaining, let failed, let reason) {
      didPartlyUndo(op, inverse: inverse, remaining: remaining)
      throw UndoError.partial(
        inverse: inverse, remaining: remaining, failed: failed, reason: reason)
    }
    return op
  }

  @discardableResult
  public mutating func redo(using operations: FileOperations) throws -> FileOp {
    guard let op = redoOps.last else { throw UndoError.nothingToRedo }
    do {
      didRedo(op, inverse: try Self.applyInverse(of: op, using: operations))
    } catch UndoError.partial(let inverse, let remaining, let failed, let reason) {
      didPartlyRedo(op, inverse: inverse, remaining: remaining)
      throw UndoError.partial(
        inverse: inverse, remaining: remaining, failed: failed, reason: reason)
    }
    return op
  }

  // Split API for callers that run the file work off the main actor. The op
  // is looked up where it is, not only on top: a step registered while the
  // undo ran sits above it, and the undone op must not stay to be undone twice.
  public func peekUndo() -> FileOp? { undoOps.last }
  public func peekRedo() -> FileOp? { redoOps.last }
  public mutating func didUndo(_ op: FileOp, inverse: FileOp) {
    Self.settle(op, inverse: inverse, remaining: nil, from: &undoOps, to: &redoOps)
  }
  public mutating func didRedo(_ op: FileOp, inverse: FileOp) {
    Self.settle(op, inverse: inverse, remaining: nil, from: &redoOps, to: &undoOps)
  }
  /// Part of `op` was undone: that part (`inverse`) becomes the redo, and what
  /// was not tried yet (`remaining`) stays to be undone next. The step that
  /// failed is in `remaining` only when its cause may pass (an unplugged
  /// disk, a silent server); refused for good, kept it would fail again on
  /// every press, blocking all steps below it.
  public mutating func didPartlyUndo(_ op: FileOp, inverse: FileOp?, remaining: FileOp?) {
    Self.settle(op, inverse: inverse, remaining: remaining, from: &undoOps, to: &redoOps)
  }
  public mutating func didPartlyRedo(_ op: FileOp, inverse: FileOp?, remaining: FileOp?) {
    Self.settle(op, inverse: inverse, remaining: remaining, from: &redoOps, to: &undoOps)
  }

  /// A step registered while an undo ran is newer than the undo, and like
  /// any new step it clears what could be redone: the inverse is dropped
  /// then. A redo's inverse always lands, or its change could not be undone.
  private static func settle(
    _ op: FileOp, inverse: FileOp?, remaining: FileOp?,
    from source: inout [FileOp], to target: inout [FileOp]
  ) {
    var buried = false
    if let index = source.lastIndex(of: op) {
      buried = index != source.count - 1
      if let remaining {
        source[index] = titled(remaining, like: op)
      } else {
        source.remove(at: index)
      }
    }
    // Items deleted outright leave nothing to redo from the Trash.
    if let inverse, !buried, !inverse.isEmpty { target.append(titled(inverse, like: op)) }
  }

  /// The inverse as the other stack keeps it: under the title of the step it
  /// reverses, so "Undo Copy" becomes "Redo Copy" and not the name of the
  /// Trash that carried the undo out. A composite keeps its title when
  /// inverted, so the wrapping happens once.
  private static func titled(_ inverse: FileOp, like op: FileOp) -> FileOp {
    inverse.title == op.title ? inverse : .composite(title: op.title, [inverse])
  }

  /// Executes the inverse of `op` on disk and returns the op describing what was done.
  ///
  /// A failure midway throws `UndoError.partial` carrying the inverse of what
  /// DID happen, so the caller can keep the stack truthful instead of retrying
  /// records that are already gone.
  public static func applyInverse(of op: FileOp, using operations: FileOperations) throws -> FileOp
  {
    switch op {
    case .rename(let from, let to, let fingerprint):
      if let failure = refusal(fingerprint, at: to) {
        throw UndoError.partial(
          inverse: nil, remaining: failure.retry ? op : nil, failed: to, reason: failure.reason)
      }
      return try orDropping(op, at: to) {
        .renamed(from: to, to: try operations.rename(to, to: from.lastPathComponent))
      }
    case .trash(let records):
      return try restoreFromTrash(records, using: operations)
    case .copy(let created):
      return .trash(try trashCreated(created, using: operations) { .copy(created: $0) })
    case .create(let title, let created):
      return .trash(try trashCreated(created, using: operations) { .create(title: title, $0) })
    case .move(let records):
      return try moveBack(records, using: operations)
    case .emptiedFolders(let folders):
      return try remake(folders)
    case .remadeFolders(let made):
      return try removeAgain(made, using: operations)
    case .permissions(let title, let records):
      return try restorePermissions(records, title: title, using: operations)
    case .defaultApp(let title, let type, let app):
      guard let store = operations.defaultApps else {
        throw DefaultAppError.failed("no default-app store")
      }
      // Symmetric: the app in charge now becomes the redo.
      let current = store.current(forType: type)
      try store.set(app, forType: type)
      return .defaultApp(title: title, type: type, app: current ?? app)
    case .customIcon(let title, let url, let state):
      // Symmetric: what is there now becomes the redo.
      let current = try CustomIcons.snapshot(url)
      return try orDropping(op, at: url) {
        try CustomIcons.restore(state, to: url)
        return .customIcon(title: title, url: url, state: current)
      }
    case .composite(let title, let parts):
      return try invertComposite(parts, title: title, using: operations)
    }
  }

  /// A new folder, document or link still as made is deleted, not trashed:
  /// it holds nothing to miss, and the Trash would only fill with empties
  /// (on a disk without a Trash it could not be undone at all). False when
  /// it must go to the Trash. A folder is emptied of the system's files and
  /// removed with `rmdir`, which refuses if anything arrived meanwhile.
  private static func deleteIfUntouched(_ record: CreatedRecord) throws -> Bool {
    guard record.isUntouched() else { return false }
    let fm = FileManager.default
    guard record.fingerprint?.isDirectory == true else {
      try fm.removeItem(at: record.url)
      return true
    }
    for name in OperationEngine.shellNoise {
      try? fm.removeItem(at: record.url.appendingPathComponent(name))
    }
    return record.url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return false }
      return rmdir(path) == 0
    }
  }

  /// Each created item goes to the Trash only while the entry at its path is
  /// still the one the operation made (edited or not); a different item under
  /// that name, or none, stops the undo there with what was done so far;
  /// `rest` rebuilds the op from the records not tried yet, and the failed
  /// one when its failure may pass.
  private static func trashCreated(
    _ created: [CreatedRecord], using operations: FileOperations,
    rest: ([CreatedRecord]) -> FileOp
  ) throws -> [TrashRecord] {
    var done: [TrashRecord] = []
    var index = 0
    func stop(_ failed: URL, _ failure: Failure) -> UndoError {
      let untried = Array(created[(failure.retry ? index : index + 1)...])
      return .partial(
        inverse: done.isEmpty ? nil : .trash(done),
        remaining: untried.isEmpty ? nil : rest(untried),
        failed: failed, reason: failure.reason)
    }
    for (position, record) in created.enumerated() {
      index = position
      guard FSIdentity.exists(record.url) else { throw stop(record.url, missing(record.url)) }
      if let failure = refusal(record.fingerprint, at: record.url) {
        throw stop(record.url, failure)
      }
      do {
        if try !deleteIfUntouched(record) { done += try operations.trash([record.url]) }
      } catch {
        throw stop(record.url, Self.failure(error, at: record.url))
      }
    }
    return done
  }

  private static func restoreFromTrash(_ records: [TrashRecord], using operations: FileOperations)
    throws
    -> FileOp
  {
    var restored: [URL] = []
    var index = records.count
    func stop(_ failed: URL, _ failure: Failure) -> UndoError {
      let untried = Array(records[..<(failure.retry ? index + 1 : index)])
      return .partial(
        inverse: restored.isEmpty ? nil : .copy(created: restored.reversed().map(CreatedRecord.of)),
        remaining: untried.isEmpty ? nil : .trash(untried), failed: failed,
        reason: failure.reason)
    }
    for (position, record) in records.enumerated().reversed() {
      index = position
      // Only the entry that went in: the Trash may have been emptied since
      // and another item trashed under the same name.
      if let failure = refusal(record.fingerprint, at: record.trashed) {
        throw stop(record.original, failure)
      }
      do {
        let dir = record.original.deletingLastPathComponent()
        restored.append(
          try operations.moveItem(
            record.trashed, into: dir, preferredName: record.original.lastPathComponent))
      } catch {
        throw stop(record.original, Self.failure(error, at: record.original))
      }
    }
    return .copy(created: restored.reversed().map(CreatedRecord.of))
  }

  /// Applies the parts in reverse order and stores the inverses in the order
  /// they were applied, so inverting the result applies THEM in reverse =
  /// the original order.
  private static func invertComposite(
    _ parts: [FileOp], title: String, using operations: FileOperations
  )
    throws -> FileOp
  {
    var inverses: [FileOp] = []
    func stop(_ untried: [FileOp], _ failed: URL, _ reason: String) -> UndoError {
      .partial(
        inverse: inverses.isEmpty ? nil : .composite(title: title, inverses),
        remaining: untried.isEmpty ? nil : .composite(title: title, untried),
        failed: failed, reason: reason)
    }
    for (index, part) in parts.enumerated().reversed() {
      let before = Array(parts[..<index])
      do {
        inverses.append(try applyInverse(of: part, using: operations))
      } catch UndoError.partial(let partInverse, let partRemaining, let failed, let reason) {
        if let partInverse { inverses.append(partInverse) }
        throw stop(before + [partRemaining].compactMap { $0 }, failed, reason)
      } catch {
        // A rename reports a plain error; the parts already reverted before it
        // (a batch rename's later names) must still reach the stack.
        guard case .rename(_, let renamed, _) = part, !inverses.isEmpty else { throw error }
        let why = Self.failure(error, at: renamed)
        throw stop(before + (why.retry ? [part] : []), renamed, why.reason)
      }
    }
    return .composite(title: title, inverses)
  }

  /// Puts every item's previous state back; the inverse carries the swapped
  /// snapshots so Redo re-applies the change.
  private static func restorePermissions(
    _ records: [PermissionRecord], title: String,
    using operations: FileOperations
  ) throws -> FileOp {
    var done: [PermissionRecord] = []
    for (index, record) in records.enumerated().reversed() {
      do {
        try operations.restorePermissions(record.before, at: record.url)
        done.append(PermissionRecord(url: record.url, before: record.after, after: record.before))
      } catch {
        let why = Self.failure(error, at: record.url)
        let untried = Array(records[..<(why.retry ? index + 1 : index)])
        throw UndoError.partial(
          inverse: done.isEmpty ? nil : .permissions(title: title, done.reversed()),
          remaining: untried.isEmpty ? nil : .permissions(title: title, untried),
          failed: record.url, reason: why.reason)
      }
    }
    return .permissions(title: title, done.reversed())
  }
}

public enum UndoError: Error, Equatable {
  case nothingToUndo
  case nothingToRedo
  /// Some records were reverted before `failed` could not be; `inverse` undoes
  /// exactly those (nil when nothing happened), and `remaining` is the part
  /// of the op not tried yet (nil when `failed` was the last).
  case partial(inverse: FileOp?, remaining: FileOp?, failed: URL, reason: String)
}
