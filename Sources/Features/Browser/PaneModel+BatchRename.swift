import Foundation

/// Rename with more than one item selected: the Batch Rename sheet, then one
/// operation through the OperationCenter and one Undo step.
extension PaneModel {
  /// Rename (F2, File ▸ Rename…, the selection menu): the inline field for
  /// one item, the Batch Rename sheet for more.
  func renameSelection() {
    if selection.count > 1 { beginBatchRename() } else { beginRename() }
  }

  func beginBatchRename() {
    let selected = selectedItems
    guard canStartMutation, !isEditingField, selected.count > 1, !refusesEssential(selected)
    else { return }
    guard selected.count <= BatchRenamePlanner.maxItems else {
      alertMessage = BatchRenamePlanner.tooManyItemsMessage
      return
    }
    becomeActive()
    let model = BatchRenameModel(items: selected.map(BatchRenameItem.init))
    batchRename = model
    Task { await model.loadFolders() }
  }

  /// The sheet's Rename button. A question about locked items comes while
  /// the sheet is still open (Cancel there leaves it open); then the sheet
  /// closes and the renames run.
  func commitBatchRename() {
    guard let model = batchRename, model.canRename else { return }
    model.isCommitting = true
    Task {
      defer { model.isCommitting = false }
      guard let (plan, unlock) = await unlockedPlan(model) else { return }
      batchRename = nil
      await runBatchRename(plan, unlock: unlock)
    }
  }

  /// The plan with locked items unlocked or, when the user skips them, kept
  /// under their names. Nil when nothing may run.
  private func unlockedPlan(_ model: BatchRenameModel) async -> (BatchRenamePlan, FileOp?)? {
    let plan = model.plan
    let changed = plan.rows.filter(\.isChanged).map(\.item.url)
    let title = BatchRenameRecord.title
    guard let (kept, unlock) = await unlockingIfNeeded(changed, title: title) else { return nil }
    guard kept.count < changed.count else { return (plan, unlock) }
    // The skipped items keep their names; the others' must still be free with them staying.
    let narrowed = await model.plan(keeping: Set(changed).subtracting(kept))
    guard narrowed.canRun else {
      batchRename = nil  // the alert shows on the pane, not over the sheet
      alertMessage = String(
        localized: "Nothing was renamed: the locked items keep names the others would take.")
      return nil
    }
    return (narrowed, unlock)
  }

  private func runBatchRename(_ plan: BatchRenamePlan, unlock: FileOp?) async {
    guard let record = await operations.runBatchRename(plan, undoPrelude: unlock) else {
      if let unlock { undo.register(unlock) }  // the unlocking happened even though no rename did
      return
    }
    for (index, row) in plan.rows.enumerated() where row.item.kind == .folder {
      let now = record.locations[index]
      if now != row.item.url { folderSizes?.folderMoved(from: row.item.url, to: now) }
    }
    await reloadAndWait()
    selection = Set(record.locations.map(\.path))
  }
}
