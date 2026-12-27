import Foundation
import Observation

/// App-wide undo for file operations. File work runs off the main actor;
/// stack bookkeeping and pane reloads happen here.
@MainActor
@Observable
final class AppUndo {
  private(set) var stack = UndoStack()
  /// An undo or redo is being carried out; the next one waits for it.
  private(set) var isReplaying = false
  var lastError: String?
  /// Called with the directories whose listings changed.
  var onDidApply: ((Set<URL>) -> Void)?
  /// Shows a line in the front window that needs no answer (the app installs it).
  @ObservationIgnored var onNotice: ((String) -> Void)?

  private(set) var operations: FileOperations
  /// Another mutator is at work (a copy or move in the OperationCenter):
  /// Undo waits, so two changes never touch the same folders at once.
  @ObservationIgnored var otherWorkRunning: () -> Bool = { false }
  /// Runs a step that copies to another volume as a transfer: the slot, the
  /// bar and Cancel (the OperationCenter installs it). Nil from it: refused.
  @ObservationIgnored var runTransfer: TransferRunner?
  typealias TransferRunner = (
    _ title: String,
    _ work:
      @escaping @Sendable (_ progress: @escaping @Sendable (OperationProgress) -> Void)
      throws -> FileOp
  ) async -> Result<FileOp, Error>?

  init(operations: FileOperations = FileOperations()) {
    self.operations = operations
  }

  /// Renames and moves on servers become undoable (the app installs this at launch).
  func installRemote(_ remote: any RemoteFileOperations) {
    operations = FileOperations(defaultApps: operations.defaultApps, remote: remote)
  }

  /// Where default apps are changed: the same store Undo uses.
  var defaultApps: (any DefaultAppStore)? { operations.defaultApps }

  var canUndo: Bool { stack.canUndo && !isReplaying && !otherWorkRunning() }
  var canRedo: Bool { stack.canRedo && !isReplaying && !otherWorkRunning() }
  var undoMenuTitle: String {
    stack.undoTitle.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo")
  }
  var redoMenuTitle: String {
    stack.redoTitle.map { String(localized: "Redo \($0)") } ?? String(localized: "Redo")
  }

  /// Called for every rename done, undone or done again here: bookmarks, open
  /// branches and Properties follow the item to its new name.
  @ObservationIgnored var onDidRename: ((_ from: URL, _ to: URL) -> Void)?

  func register(_ op: FileOp) {
    stack.push(op)
    reportRenames(in: op)
  }

  private func reportRenames(in op: FileOp) {
    for rename in op.renames { onDidRename?(rename.from, rename.to) }
  }

  /// Folders and files the user trashed or deleted here. A pane that showed
  /// one leaves it without an alert: the user knows where it went.
  @ObservationIgnored private var removedPaths: Set<String> = []

  func noteRemoved(_ urls: [URL]) {
    removedPaths.formUnion(urls.map(\.standardizedFileURL.path))
  }

  /// Undoing a step takes away what it made, some of it without the Trash.
  private func noteRemovals(_ op: FileOp, inverse: FileOp, _ direction: Direction) {
    let returned = direction == .redo ? inverse.createdURLs : []
    removedPaths.subtract(op.removedPaths.union(returned.map(\.standardizedFileURL.path)))
    removedPaths.formUnion(inverse.removedPaths)
    if direction == .undo { noteRemoved(op.createdURLs) }
  }

  func wasRemovedHere(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    return removedPaths.contains { FSIdentity.path(path, isInside: $0) }
  }

  func undo() async { await apply(.undo) }
  func redo() async { await apply(.redo) }

  private enum Direction { case undo, redo }

  private func apply(_ direction: Direction) async {
    let next = direction == .undo ? stack.peekUndo() : stack.peekRedo()
    guard !isReplaying, !otherWorkRunning(), let op = next else { return }
    isReplaying = true
    defer { isReplaying = false }
    let notes = NoteList()
    defer { report(notes.items) }
    do {
      guard let inverse = try await invert(op, direction, notes: notes) else { return }
      record(op, inverse: inverse, direction)
      noteRemovals(op, inverse: inverse, direction)
      // An inverse is stored as the step that undoes it: it describes what was just done.
      reportRenames(in: inverse)
      onDidApply?(op.affectedDirectories.union(inverse.affectedDirectories))
      if direction == .undo { sayTrashed(op.trashedCreated(by: inverse)) }
    } catch UndoError.partial(let inverse, let remaining, let failed, let reason) {
      // Part of it happened: the stack must reflect that, or the next step
      // would retry records that are already gone.
      recordPart(op, inverse: inverse, remaining: remaining, direction)
      if direction == .undo, let inverse { sayTrashed(op.trashedCreated(by: inverse)) }
      onDidApply?(op.affectedDirectories)
      let name = NameDirection.isolated(failed.lastPathComponent)
      lastError =
        direction == .undo
        ? String(localized: "Couldn’t fully undo \(op.title): “\(name)”: \(reason)")
        : String(localized: "Couldn’t fully redo \(op.title): “\(name)”: \(reason)")
    } catch {
      let reason = ErrorText.message(for: error)
      lastError =
        direction == .undo
        ? String(localized: "Couldn’t undo \(op.title): \(reason)")
        : String(localized: "Couldn’t redo \(op.title): \(reason)")
    }
  }

  /// The file work of one step, off the main actor; nil when the transfer
  /// slot refused it. A step that copies to another volume goes through
  /// `runTransfer`, everything else straight to a GCD thread.
  private func invert(_ op: FileOp, _ direction: Direction, notes: NoteList) async throws
    -> FileOp?
  {
    let fileOperations = operations
    let copies = await Self.offPool { op.movesAcrossVolumes(using: fileOperations) }
    guard let runTransfer, (try? copies.get()) == true else {
      return try await Self.offPool { try UndoStack.applyInverse(of: op, using: fileOperations) }
        .get()
    }
    let title =
      direction == .undo
      ? String(localized: "Undo \(op.title)") : String(localized: "Redo \(op.title)")
    let result = await runTransfer(title) { progress in
      var hooked = fileOperations
      hooked.transfer = TransferHooks(progress: progress) { note in notes.append(note) }
      return try UndoStack.applyInverse(of: op, using: hooked)
    }
    return try result?.get()
  }

  /// Undoing a copy or a new item moves it to the Trash: said once, without
  /// a question, so whatever was added to it since is known to be there.
  private func sayTrashed(_ urls: [URL]) {
    guard let first = urls.first else { return }
    if urls.count == 1 {
      let name = NameDirection.isolated(first.lastPathComponent)
      onNotice?(String(localized: "“\(name)” was moved to the Trash."))
    } else {
      onNotice?(String(localized: "\(urls.count) items were moved to the Trash."))
    }
  }

  /// What came back with parts left behind on the other volume.
  private func report(_ notes: [Rejection]) {
    guard !notes.isEmpty else { return }
    let message = OperationCenter.describe(rejected: notes)
    lastError = lastError.map { "\($0)\n\n\(message)" } ?? message
  }

  private func record(_ op: FileOp, inverse: FileOp, _ direction: Direction) {
    switch direction {
    case .undo: stack.didUndo(op, inverse: inverse)
    case .redo: stack.didRedo(op, inverse: inverse)
    }
  }

  private func recordPart(
    _ op: FileOp, inverse: FileOp?, remaining: FileOp?, _ direction: Direction
  ) {
    switch direction {
    case .undo: stack.didPartlyUndo(op, inverse: inverse, remaining: remaining)
    case .redo: stack.didPartlyRedo(op, inverse: inverse, remaining: remaining)
    }
  }

  /// Inverting blocks (file moves, and a server rename waits for its async
  /// provider): a GCD thread does it, never one of the cooperative pool's few.
  private static func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T)
    async -> Result<T, Error>
  {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: Result { try work() })
      }
    }
  }
}

/// Notes a transfer sends from its own thread, read once it is done.
private final class NoteList: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`: appended on the copying thread, read on the main actor after it.
  private var stored: [Rejection] = []

  func append(_ note: Rejection) {
    lock.lock()
    defer { lock.unlock() }
    stored.append(note)
  }

  var items: [Rejection] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
