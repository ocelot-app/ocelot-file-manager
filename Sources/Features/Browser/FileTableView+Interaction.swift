import AppKit
import SwiftUI

/// The table's input: clicks and rename, keys, the context menu, drag and drop.
extension FileTableView.Coordinator {
  // MARK: Double-click opens; a slow second click on the name renames

  /// Any double-click opens — on the icon, the name or the rest of the row:
  /// the name must not be a rename trap.
  @objc func doubleClicked(_ sender: Any?) {
    guard let table else { return }
    model.slowClickRenameTask?.cancel()
    let row = table.clickedRow
    guard row >= 0, row < items.count else { return }
    let item = items[row]
    let ids =
      table.selectedRowIndexes.contains(row)
      ? Set(table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].id : nil })
      : [item.id]
    model.open(ids)
  }

  /// Called BEFORE AppKit handles the click (selection still shows the state
  /// before it): a single click on the NAME TEXT of the row that is already the
  /// sole selection arms a rename that fires after the double-click interval
  /// unless a second click (→ open) cancels it. Same arbitration as the grid.
  func mouseDown(_ event: NSEvent) {
    guard let table, event.clickCount == 1, !model.isMutating else { return }
    let point = table.convert(event.locationInWindow, from: nil)
    let row = table.row(at: point)
    guard row >= 0, row < items.count, table.selectedRowIndexes == IndexSet(integer: row) else {
      return
    }
    let nameColumn = table.column(withIdentifier: Self.nameColumnID)
    guard table.column(at: point) == nameColumn,
      let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: false)
        as? NSTableCellView,
      let text = cell.textField
    else { return }
    let local = text.convert(event.locationInWindow, from: nil)
    let textWidth = min(text.bounds.width, text.attributedStringValue.size().width + 4)
    guard local.y >= 0, local.y <= text.bounds.height, local.x >= 0, local.x <= textWidth else {
      return
    }
    model.armSlowClickRename(of: items[row])
  }

  // MARK: Inline rename

  /// Starts the field editor on the next run-loop turn: `apply` runs inside a
  /// SwiftUI update pass, and changing the first responder there can end a
  /// previous edit (→ `commitRename`) re-entrantly.
  func beginEditing(row: Int) {
    guard let table else { return }
    editingRow = row
    let nameColumn = table.column(withIdentifier: Self.nameColumnID)
    DispatchQueue.main.async { [weak self, weak table] in
      guard let self, let table, self.editingRow == row, row < self.items.count,
        let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: true)
          as? NSTableCellView,
        let text = cell.textField
      else { return }
      let item = self.items[row]
      text.stringValue = item.name  // the real name, never the marked display form
      text.isEditable = true
      text.isSelectable = true
      table.scrollRowToVisible(row)
      table.window?.makeFirstResponder(text)
      text.currentEditor()?.selectedRange = TextSelectionService.stemRange(
        of: item.name, isDirectory: item.isDirectory)
    }
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let text = notification.object as? NSTextField, let row = editingRow else { return }
    editingRow = nil
    text.isEditable = false
    text.isSelectable = false
    let newName = text.stringValue
    // Back to the shown form until the reload redraws the row.
    if row < items.count { text.stringValue = NameDirection.plain(items[row].name) }
    if model.renamingID != nil { model.commitRename(newName) }
    table?.window?.makeFirstResponder(table)
    redrawEditedRow(row)
  }

  /// The row was left out of every redraw while its name was typed (`rowsToRedraw`).
  private func redrawEditedRow(_ row: Int) {
    guard let table, row < table.numberOfRows else { return }
    table.reloadData(
      forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(0..<table.numberOfColumns))
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      guard let text = control as? NSTextField else { return false }
      let edited = editingRow
      editingRow = nil
      if let row = rowByID[model.renamingID ?? ""], row < items.count {
        text.stringValue = NameDirection.plain(items[row].name)
      }
      text.isEditable = false
      text.isSelectable = false
      model.cancelRename()
      table?.window?.makeFirstResponder(table)
      if let edited { redrawEditedRow(edited) }
      return true
    }
    return false
  }

  // MARK: Keyboard (table is first responder; SwiftUI onKeyPress does not see these)

  /// The list has just appeared (TakesKeyboard does this for the other
  /// views). Only a keyboard that nothing else holds is taken: a click in the
  /// sidebar that opens a folder leaves the keyboard there.
  func takeKeyboard() {
    Task { [weak self] in
      try? await Task.sleep(for: Timing.keyboardSettleDelay)
      guard let self, let table, let window = table.window, model.givesKeyboardToNewView
      else { return }
      let holder = window.firstResponder
      let isFree = holder === window || (holder as? NSView).map(table.isDescendant(of:)) == true
      if isFree { window.makeFirstResponder(table) }
    }
  }

  func handleKey(_ event: NSEvent) -> Bool {
    guard editingRow == nil, let key = PaneKey(event: event) else { return false }
    let rightToLeft = table?.userInterfaceLayoutDirection == .rightToLeft
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    return model.handle(
      key.inReadingOrder(rightToLeft: rightToLeft), command: flags.contains(.command),
      shift: flags.contains(.shift), registry: registry)
  }

  // MARK: Context menu

  func menu(for event: NSEvent) -> NSMenu? {
    guard let table else { return nil }
    let point = table.convert(event.locationInWindow, from: nil)
    let row = table.row(at: point)
    if row >= 0, row < items.count {
      if !table.selectedRowIndexes.contains(row) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      }
      let ids = Set(table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].id : nil })
      return NSHostingMenu(
        rootView: SelectionContextMenu(model: model, ids: ids).environment(registry))
    }
    table.deselectAll(nil)
    return NSHostingMenu(rootView: BackgroundContextMenu(model: model).environment(registry))
  }

  // MARK: Drag source

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting?
  {
    guard row < items.count else { return nil }
    model.slowClickRenameTask?.cancel()  // the click on the name became a drag
    guard items[row].url.isFileURL else {
      let drag = promisedDrag ?? PromisedDrag(model: model)
      promisedDrag = drag
      return drag.promise(items[row])
    }
    let item = NSPasteboardItem()
    item.setString(items[row].url.absoluteString, forType: .fileURL)
    if let data = DragDrop.encodeInternal(
      [items[row].url], allowing: DragDrop.ownOperations)
    {
      item.setData(data, forType: NSPasteboard.PasteboardType(DragDrop.pathsType.identifier))
    }
    return item
  }

  /// The rows of this drag are all on the pasteboard; the next drag starts its own promises.
  func tableView(
    _ tableView: NSTableView, draggingSession session: NSDraggingSession,
    willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet
  ) {
    promisedDrag = nil
  }

  // MARK: Drop target

  func tableView(
    _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
    proposedDropOperation operation: NSTableView.DropOperation
  ) -> NSDragOperation {
    if operation == .on, row >= 0, row < items.count,
      let folder = PaneModel.dropDestination(for: items[row])
    {
      return dropOperation(info, into: folder)  // onto a folder row
    }
    tableView.setDropRow(-1, dropOperation: .on)  // whole table = current folder
    guard let folder = model.listingDropDestination else { return [] }
    return dropOperation(info, into: folder)
  }

  private func dropOperation(_ info: NSDraggingInfo, into folder: URL) -> NSDragOperation {
    model.dropEffect(of: info.draggingPasteboard, into: folder)
      .operation(allowedBy: info.draggingSourceOperationMask)
  }

  func tableView(
    _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
    dropOperation: NSTableView.DropOperation
  ) -> Bool {
    let onRow = (row >= 0 && row < items.count) ? PaneModel.dropDestination(for: items[row]) : nil
    guard let destination = onRow ?? model.listingDropDestination else { return false }
    return model.handleDrop(
      DragDrop.droppedItems(on: info.draggingPasteboard), into: destination)
  }
}
