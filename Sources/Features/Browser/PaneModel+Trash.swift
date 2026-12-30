import Foundation

/// Delete moves to the Trash (asking first if the user wants that); an
/// item on a volume without a Trash, or Shift+Delete, asks about deleting
/// permanently. Each goes through `performMutation`, one at a time.
extension PaneModel {
  /// Delete, ⌘⌫, the Delete command: asks first (`confirmTrash`) unless the
  /// user turned that off. Dropping on the Trash and a broken link's "Move
  /// to Trash" do not ask: their target was chosen already.
  func requestTrash() {
    let targets = selectedItems
    guard renamesAndDeletesItems, !targets.isEmpty, !refusesEssential(targets) else { return }
    // A server has no Trash: one question, which says so, not two.
    guard !isRemote else {
      askToDeletePermanently(targets, message: Self.deletedImmediately(targets.count))
      return
    }
    guard asksBeforeTrash() else {
      trash(targets)
      return
    }
    ask(toTrashIfAny: targets, fromTree: false)
  }

  /// "You can put it back" only where there is a Trash to put it back from:
  /// a share, some disks and the Trash itself have none, and there the one
  /// question is whether to delete for good.
  private func ask(toTrashIfAny targets: [FileItem], fromTree: Bool) {
    guard targets.contains(where: { Self.mayLackTrash($0.url) }) else {
      ask(toTrash: targets, fromTree: fromTree)
      return
    }
    let urls = targets.map(\.url)
    let place = currentURL
    Task {
      // No answer in time: the Trash finds out itself.
      let anyTrash =
        (try? await NetworkIO.run(timeout: NetworkIO.statTimeout) {
          urls.contains { !TrashFolders.holds($0) && FileOperations.hasTrash(for: $0) }
        }) ?? true
      // A refresh of the folder meanwhile is no reason to forget the key press.
      guard fromTree || currentURL == place, pendingTrash == nil, pendingPermanentDelete == nil
      else { return }
      if anyTrash {
        ask(toTrash: targets, fromTree: fromTree)
      } else {
        askToDeletePermanently(
          targets, message: Self.deletedImmediately(targets.count), fromTree: fromTree)
      }
    }
  }

  /// The startup disk has a Trash: only another volume, or a Trash folder, is asked.
  private static func mayLackTrash(_ url: URL) -> Bool {
    let path = url.path
    return path.hasPrefix("/Volumes/") || path.contains("/.Trash")
      || MountTable.shared.isNetwork(url)
  }

  /// Shows the question and fingerprints the items it shows: another item
  /// can take a name while the question is open (an app saving, a sync
  /// client), and a list of search results would not show it.
  private func ask(toTrash targets: [FileItem], fromTree: Bool) {
    let urls = targets.map(\.url)
    pendingFromTree = fromTree
    pendingDeleteCheck = Task.detached(priority: .userInitiated) { DeletionCheck.taking(urls) }
    pendingTrash = targets
  }

  /// Move to Trash for a row of the sidebar tree: its item alone, whatever the
  /// pane shows or has selected.
  func requestTrash(of subject: TreeSubject) {
    let item = subject.item
    guard !refusesEssential([item]), subject.mayGo else { return }
    if asksBeforeTrash() {
      ask(toTrashIfAny: [item], fromTree: true)
    } else {
      trash([item], fromTree: true)
    }
  }

  /// Only the items that are still the ones the question showed go; the
  /// others are named.
  func confirmTrash() {
    guard let targets = pendingTrash, let check = pendingDeleteCheck else { return }
    let fromTree = pendingFromTree
    pendingTrash = nil
    pendingDeleteCheck = nil
    Task {
      let outcome = await Task.detached(priority: .userInitiated) {
        await check.value.sort(targets.map(\.url))
      }.value
      reportLeft(outcome)
      let same = Set(outcome.deletable)
      trash(targets.filter { same.contains($0.url) }, fromTree: fromTree)
    }
  }

  func trashSelection() { trash(selectedItems) }

  /// The provider that changes `items`: the pane's for its own listing, the
  /// item's own for a row of the tree, which may be on another file system.
  private func provider(changing items: [FileItem], fromTree: Bool) throws
    -> any FileSystemProvider
  {
    try providers.require(fromTree ? items.first?.url ?? currentURL : currentURL)
  }

  /// `items` left their folder. A command of the pane clears the selection
  /// with them; one of the tree leaves the user's selection alone (the
  /// listing drops what is gone) and says which folders changed.
  private func didRemove(_ items: [FileItem], fromTree: Bool) async {
    guard fromTree else {
      await reloadAndWait()
      selection = []
      return
    }
    await didChangeFromTree(in: Set(items.map { $0.url.deletingLastPathComponent() }))
  }

  private func trash(_ selected: [FileItem], fromTree: Bool = false) {
    guard !selected.isEmpty else { return }
    let title = String(localized: "Move to Trash")
    Task {
      // Locked items refuse the Trash: unlock them first (undo re-locks) or leave them out.
      let outermost = Self.outermost(selected).map(\.url)
      guard let (urls, unlock) = await unlockingIfNeeded(outermost, title: title), !urls.isEmpty
      else { return }
      let kept = Set(urls)
      let targets = selected.filter { kept.contains($0.url) }
      // Whatever happens below (a refusal by `perform`, an error), the items
      // stay unlocked: Undo must be able to lock them again.
      var unlockRegistered = false
      defer { if !unlockRegistered, let unlock { self.undo.register(unlock) } }
      await performMutation(title: title) {
        let provider = try self.provider(changing: targets, fromTree: fromTree)
        do {
          let records = try await provider.trash(urls)
          self.undo.noteRemoved(records.map(\.original))
          self.undo.register(Self.compose(unlock, .trash(records), title: title))
          unlockRegistered = true
          for target in targets where target.isNavigable {
            self.folderSizes?.folderRemoved(target.url)
          }
        } catch FileOperationError.noTrashOnVolume {
          // A server: none of the items has a Trash.
          if let unlock { self.undo.register(unlock) }
          unlockRegistered = true
          self.askToDeletePermanently(
            targets, message: Self.deletedImmediately(targets.count), fromTree: fromTree)
          return
        } catch FileOperationError.untrashable(let done, let items) {
          // The others went to the Trash; only these are asked about.
          self.registerTrashed(done, unlock: unlock, title: title)
          unlockRegistered = true
          let left = Set(items)
          self.askToDeletePermanently(
            targets.filter { left.contains($0.url) },
            message: done.isEmpty
              ? Self.deletedImmediately(items.count)
              : String(
                localized:
                  "The other items were moved to the Trash. These will be deleted immediately. You can’t undo this action."
              ), fromTree: fromTree)
          if done.isEmpty { return }
        } catch FileOperationError.partialTrash(let done, let failed, let reason) {
          self.registerPartialTrash(
            done, failed: failed, reason: reason, unlock: unlock, title: title)
          unlockRegistered = true
        }
        await self.didRemove(targets, fromTree: fromTree)
      }
    }
  }

  /// Search results can select a folder and an item inside it: the folder
  /// takes the item along, and a second pass would only find it gone.
  private static func outermost(_ items: [FileItem]) -> [FileItem] {
    let kept = Set(FSIdentity.outermost(items.map(\.url)))
    return items.filter { kept.contains($0.url) }
  }

  /// True, with the reason in the alert, when `items` hold a folder the
  /// system needs (`EssentialFolders`): refused at once, as the system file
  /// manager does, rather than asked about and then refused.
  func refusesEssential(_ items: [FileItem]) -> Bool {
    let listed = items.map { (url: $0.url, isLink: $0.isSymlink) }
    guard let refusal = EssentialFolders.listedRefusal(of: listed) else { return false }
    alertMessage = ErrorText.message(for: refusal)
    return true
  }

  /// Moves `urls` — files anywhere on local volumes, not only in this folder —
  /// to the Trash as one Undo step, through the same locked-item and
  /// no-Trash handling as the selection. Returns what reached the Trash.
  @discardableResult
  func moveToTrash(_ urls: [URL]) async -> [URL] {
    let local = FSIdentity.outermost(urls.filter(\.isFileURL))
    guard !local.isEmpty else { return [] }
    let title = String(localized: "Move to Trash")
    guard let (unlocked, unlock) = await unlockingIfNeeded(local, title: title), !unlocked.isEmpty
    else { return [] }
    var trashed: [URL] = []
    await performMutation(title: title) {
      let operations = FileOperations()
      do {
        let records = try await Task.detached(priority: .userInitiated) {
          try operations.trash(unlocked)
        }.value
        self.undo.register(Self.compose(unlock, .trash(records), title: title))
        trashed = records.map(\.original)
      } catch FileOperationError.partialTrash(let done, let failed, let reason) {
        self.registerPartialTrash(
          done, failed: failed, reason: reason, unlock: unlock, title: title)
        trashed = done.map(\.original)
      } catch FileOperationError.untrashable(let done, let items) {
        // Nothing is deleted from here without a question: those items stay.
        self.registerTrashed(done, unlock: unlock, title: title)
        let error = FileOperationError.untrashable(done: done, items: items)
        self.alertMessage = String(localized: "\(title) failed: \(ErrorText.message(for: error))")
        trashed = done.map(\.original)
      }
      self.folderSizes?.invalidate(Set(trashed.map { $0.deletingLastPathComponent() }))
      await self.reloadAndWait()
    }
    return trashed
  }

  /// A Trash that stopped part-way: what went is one Undo step (with the
  /// unlock, so Undo locks the items again), and the item that stopped it is named.
  private func registerPartialTrash(
    _ done: [TrashRecord], failed: URL, reason: String, unlock: FileOp?, title: String
  ) {
    registerTrashed(done, unlock: unlock, title: title)
    alertMessage = String(
      localized:
        "Couldn’t move “\(NameDirection.isolated(failed.lastPathComponent))” to Trash: \(reason)")
  }

  /// What went to the Trash is one Undo step, with the unlock, so Undo
  /// locks the items again; with nothing trashed, only the unlock.
  private func registerTrashed(_ done: [TrashRecord], unlock: FileOp?, title: String) {
    if !done.isEmpty {
      undo.register(Self.compose(unlock, .trash(done), title: title))
    } else if let unlock {
      undo.register(unlock)
    }
  }

  /// The system file manager's own words where an item can't go to the
  /// Trash: what happens, not why (a "volume without a Trash" means nothing
  /// to most people).
  private static func deletedImmediately(_ count: Int) -> String {
    count == 1
      ? String(localized: "This item will be deleted immediately. You can’t undo this action.")
      : String(localized: "\(count) items will be deleted immediately. You can’t undo this action.")
  }

  /// Shift+Delete / "Delete Permanently…": asks first, then `confirmPermanentDelete`.
  func requestPermanentDelete() {
    let targets = selectedItems
    guard renamesAndDeletesItems, !targets.isEmpty, !refusesEssential(targets) else { return }
    askToDeletePermanently(targets, message: String(localized: "This cannot be undone."))
  }

  /// Delete Permanently… for a row of the sidebar tree.
  func requestPermanentDelete(of subject: TreeSubject) {
    guard !refusesEssential([subject.item]), subject.mayGo else { return }
    askToDeletePermanently(
      [subject.item], message: String(localized: "This cannot be undone."), fromTree: true)
  }

  /// Shows the question and fingerprints the items it shows: the answer
  /// may come minutes later, and deletes only those same items.
  private func askToDeletePermanently(
    _ selected: [FileItem], message: String, fromTree: Bool = false
  ) {
    // The question counts what is deleted by name: an item inside a folder
    // of the same selection goes with that folder.
    let targets = Self.outermost(selected)
    let urls = targets.map(\.url)
    pendingFromTree = fromTree
    pendingDeleteCheck = Task.detached(priority: .userInitiated) { DeletionCheck.taking(urls) }
    pendingDeleteMessage = message
    pendingPermanentDelete = targets
  }

  func confirmPermanentDelete() {
    guard let targets = pendingPermanentDelete, let check = pendingDeleteCheck else { return }
    let fromTree = pendingFromTree
    pendingPermanentDelete = nil
    pendingDeleteCheck = nil
    let title = String(localized: "Delete")
    let asked = targets.map(\.url)
    Task {
      let outcome = await Task.detached(priority: .userInitiated) {
        await check.value.sort(asked)
      }.value
      defer { self.reportLeft(outcome) }
      // Checked before unlocking: an item that took another's place is not unlocked either.
      // Nothing to undo after a permanent deletion, so the unlocking is not registered.
      guard !outcome.deletable.isEmpty,
        let (urls, _) = await unlockingIfNeeded(
          outcome.deletable, title: title, canUndo: false), !urls.isEmpty
      else { return }
      await performMutation(title: title) {
        let provider = try self.provider(changing: targets, fromTree: fromTree)
        try await provider.deletePermanently(urls)
        self.undo.noteRemoved(urls)
        await self.didRemove(targets, fromTree: fromTree)
      }
    }
  }

  /// Said after the deletion, unless its own failure is being said already.
  private func reportLeft(_ outcome: DeletionCheck.Outcome) {
    guard alertMessage == nil else { return }
    if !outcome.changed.isEmpty {
      reportChangedBeforeDeletion(outcome.changed)
    } else if outcome.gone.count == 1, let name = outcome.gone.first?.lastPathComponent {
      showNotice(
        String(localized: "“\(NameDirection.isolated(name))” is no longer available."))
    } else if !outcome.gone.isEmpty {
      showNotice(String(localized: "Some items are no longer available."))
    }
  }

  private func reportChangedBeforeDeletion(_ changed: [URL]) {
    if changed.count == 1, let name = changed.first?.lastPathComponent {
      alertMessage = String(
        localized:
          "“\(NameDirection.isolated(name))” changed after you chose to delete it, so it was not deleted."
      )
    } else {
      alertMessage = String(
        localized:
          "\(changed.count) items changed after you chose to delete them, so they were not deleted."
      )
    }
  }
}
