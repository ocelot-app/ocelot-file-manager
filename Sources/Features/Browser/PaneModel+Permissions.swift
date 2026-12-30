import Foundation

/// Locked items stand in the way of a rename, move or deletion: the user is
/// asked whether to unlock them.
struct LockedItemsPrompt: Identifiable {
  enum Choice { case unlockAndContinue, skip, cancel }

  let id = UUID()
  let locked: [URL]
  let title: String
  /// Skipping only makes sense while something unlocked remains.
  let canSkip: Bool
  /// Undo locks them again; after a permanent deletion there is nothing to lock.
  let canUndo: Bool
  private let gate = OneShotGate()
  private let callback: (Choice) -> Void

  init(
    locked: [URL], title: String, canSkip: Bool, canUndo: Bool = true,
    decide: @escaping (Choice) -> Void
  ) {
    self.locked = locked
    self.title = title
    self.canSkip = canSkip
    self.canUndo = canUndo
    self.callback = decide
  }

  /// Only the first decision counts (the dialog's dismissal also reports one).
  func decide(_ choice: Choice) {
    guard gate.claim() else { return }
    callback(choice)
  }
}

/// Permissions and flags: Apply from the Info panel, Lock/Unlock,
/// and the pre-flight that unlocks items a rename, move or deletion would trip on.
extension PaneModel {
  // MARK: Editing

  /// Whether Properties of `urls` are the server's to change. A sidebar row
  /// may be on another volume than the folder on screen.
  func isOnNetwork(_ urls: [URL]) -> Bool {
    guard window?.inspectedRow != nil else { return isNetworkVolume }
    return urls.contains { MountTable.shared.isNetwork($0) }
  }

  /// Properties ▸ Apply (confirmed): every pending edit as one Undo step.
  /// The self-lockout rule is checked again: the item may have changed owner
  /// since the edit was made.
  func applyDraft(_ draft: PermissionsDraft, to permissions: [FilePermissions]) {
    if let issue = draft.validationIssue(for: permissions) {
      alertMessage = issue
      return
    }
    let changes = permissions.map { (url: $0.url, change: draft.change(for: $0)) }.filter {
      !$0.change.isEmpty
    }
    draft.reset()
    writePermissions(changes, title: "Permissions")
  }

  /// Writes off the main actor. Whatever succeeded before a failure is still
  /// undoable; the failure names the item.
  func writePermissions(
    _ changes: [(url: URL, change: PermissionChange)], title resource: LocalizedStringResource
  ) {
    guard !changes.isEmpty else { return }
    let title = String(localized: resource)
    Task {
      await performMutation(title: title) {
        let outcome = await Task.detached(priority: .userInitiated) { Self.apply(changes) }.value
        if !outcome.records.isEmpty {
          self.undo.register(.permissions(title: title, outcome.records))
        }
        self.permissionsVersion &+= 1
        await self.reloadAndWait()
        await self.window?.sidebar?.attributesChanged(at: changes.map(\.url))
        if let failure = outcome.failure { self.alertMessage = Self.message(for: failure) }
      }
    }
  }

  func writePermissions(_ change: PermissionChange, to urls: [URL], title: LocalizedStringResource)
  {
    writePermissions(urls.map { (url: $0, change: change) }, title: title)
  }

  struct PermissionOutcome: Sendable {
    var records: [PermissionRecord] = []
    var failure: (url: URL, error: Error)?
  }

  /// Stops at the first failure: the records so far are the undo.
  nonisolated static func apply(_ changes: [(url: URL, change: PermissionChange)])
    -> PermissionOutcome
  {
    let service = PermissionService()
    var outcome = PermissionOutcome()
    for item in changes {
      do {
        outcome.records.append(try service.apply(item.change, to: item.url))
      } catch {
        outcome.failure = (item.url, error)
        return outcome
      }
    }
    return outcome
  }

  static func message(for failure: (url: URL, error: Error)) -> String {
    String(
      localized:
        "Couldn’t change “\(NameDirection.isolated(failure.url.lastPathComponent))”: \(ErrorText.message(for: failure.error))"
    )
  }

  // MARK: Lock / Unlock

  /// The context menu says "Unlock" only when every selected item is locked.
  var selectionIsLocked: Bool {
    !selectedItems.isEmpty && selectedItems.allSatisfy(\.isLocked)
  }

  var canLockSelection: Bool {
    !selectedItems.isEmpty && !isInsideArchive
      && selectedItems.allSatisfy { $0.url.isFileURL && !$0.isSymlink }
  }

  func toggleLockOfSelection() {
    guard canLockSelection else { return }
    let lock = !selectionIsLocked
    writePermissions(
      .flag(.locked, on: lock), to: selectedURLs,
      title: lock ? "Lock" : "Unlock")
  }

  // MARK: Locked items in the way

  /// Rename, move and deletion fail with EPERM on a locked item. When `urls`
  /// contain any, asks: unlock and go on, skip them, or cancel. Returns the
  /// urls to proceed with and the unlocking as an undo op (so Undo re-locks),
  /// or nil when the user cancelled.
  func unlockingIfNeeded(_ urls: [URL], title: String, canUndo: Bool = true) async
    -> (urls: [URL], unlock: FileOp?)?
  {
    let locked = await Task.detached(priority: .userInitiated) {
      PermissionService.lockedItems(among: urls)
    }.value
    guard !locked.isEmpty else { return (urls, nil) }
    // One question at a time: a second prompt would replace the first and leave
    // its caller suspended forever (Backspace held down repeats the command).
    guard lockedItemsPrompt == nil else { return nil }
    let canSkip = locked.count < urls.count
    switch await askAboutLocked(locked, title: title, canSkip: canSkip, canUndo: canUndo) {
    case .cancel:
      return nil
    case .skip:
      let skipped = Set(locked)
      return (urls.filter { !skipped.contains($0) }, nil)
    case .unlockAndContinue:
      let unlocking = locked.map { (url: $0, change: PermissionChange.flag(.locked, on: false)) }
      let outcome = await Task.detached(priority: .userInitiated) { Self.apply(unlocking) }.value
      let unlockTitle = String(localized: "Unlock")
      if let failure = outcome.failure {
        if !outcome.records.isEmpty {
          undo.register(.permissions(title: unlockTitle, outcome.records))
        }
        alertMessage = Self.message(for: failure)
        return nil
      }
      return (urls, .permissions(title: unlockTitle, outcome.records))
    }
  }

  private func askAboutLocked(_ locked: [URL], title: String, canSkip: Bool, canUndo: Bool) async
    -> LockedItemsPrompt.Choice
  {
    await withCheckedContinuation { continuation in
      lockedItemsPrompt = LockedItemsPrompt(
        locked: locked, title: title, canSkip: canSkip, canUndo: canUndo
      ) { choice in
        continuation.resume(returning: choice)
      }
    }
  }

  /// A pane that goes away answers its open question, so the waiting command returns.
  func cancelLockedItemsPrompt() {
    lockedItemsPrompt?.decide(.cancel)
    lockedItemsPrompt = nil
  }

  /// The op and the unlocking that made it possible, undone together: the
  /// item comes back first, then its lock.
  static func compose(_ unlock: FileOp?, _ op: FileOp, title: String) -> FileOp {
    guard let unlock else { return op }
    return .composite(title: title, [unlock, op])
  }
}
