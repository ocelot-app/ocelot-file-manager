import Foundation

/// What a press on a cell already did, so the click that ends it does not do it again.
struct CellPress {
  let id: FileItem.ID
  /// The item was the only one selected before the press (a slow second click renames).
  let wasSoleSelection: Bool
  /// ⌘/⇧ toggled the item on press.
  let toggled: Bool
}

/// Grid / gallery clicks: select on press, open on double-click, no
/// gesture-arbitration delay.
extension PaneModel {
  /// The pane as the menu bar sees it: none while a sheet covers its window.
  /// The keyboard is in the sheet then, and a menu shortcut would act on the
  /// files behind it: ⌘⌫ in an address field would trash the selection.
  var forMenuBar: PaneModel? { window?.isUnderSheet == true ? nil : self }

  /// Whether a file view of this pane takes the keyboard when it appears: a
  /// new view mode replaces the view that had it.
  var givesKeyboardToNewView: Bool { isActivePane && !isEditingText }

  /// Press on a grid or filmstrip cell: the selection changes at once.
  /// SwiftUI reports a tap only on release, and never for a press
  /// held too long, so selecting in `cellClicked` alone felt late and a long
  /// press selected nothing. A press on an item that is already selected
  /// keeps the selection, so several items can be dragged; the click that
  /// ends the press narrows it. ⌘/⇧ toggle here.
  func cellPressed(_ item: FileItem) {
    slowClickRenameTask?.cancel()
    let keys = input()
    let toggles = keys.isCommandDown || keys.isShiftDown
    cellPress = CellPress(
      id: item.id, wasSoleSelection: selection == [item.id], toggled: toggles)
    if toggles {
      toggleSelection(of: item)
    } else if !selection.contains(item.id) {
      selection = [item.id]
    }
  }

  /// Click (on release) in a grid or filmstrip cell. Only a single-click
  /// gesture is attached to the cell: with ANY TapGesture(count: 2) present
  /// (exclusive or simultaneous) macOS holds the single click back for the
  /// whole double-click interval. The second click of a double-click arrives
  /// as another tap with clickCount 2 and opens. What the press already did
  /// (`cellPressed`) is not done again; without a press (a probe, a test)
  /// the click does it all. A click on the NAME of the already sole-selected
  /// item starts a rename after the double-click interval, unless that
  /// second click lands first.
  func cellClicked(_ item: FileItem, onName: Bool) {
    DebugProbes.mark("click")
    let keys = input()
    let press = cellPress?.id == item.id ? cellPress : nil
    cellPress = nil
    if keys.clickCount >= 2 {
      cellDoubleClicked(item)
      return
    }
    slowClickRenameTask?.cancel()
    if let press, press.toggled { return }
    if press == nil, keys.isCommandDown || keys.isShiftDown {
      toggleSelection(of: item)
      return
    }
    let wasSoleSelection = press?.wasSoleSelection ?? (selection == [item.id])
    selection = [item.id]
    guard onName, wasSoleSelection, !isMutating else { return }
    armSlowClickRename(of: item)
  }

  private func toggleSelection(of item: FileItem) {
    if selection.contains(item.id) {
      selection.remove(item.id)
    } else {
      selection.insert(item.id)
    }
  }

  /// Rename after the double-click interval unless a second click opens first
  /// (grid, filmstrip and the list's name cell all arbitrate the same way).
  func armSlowClickRename(of item: FileItem) {
    slowClickRenameTask?.cancel()
    // A click on a name that can't change is only a click, never an alert.
    guard EssentialFolders.listedRefusal(of: [(item.url, item.isSymlink)]) == nil else { return }
    let interval = slowClickInterval()
    slowClickRenameTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(interval))
      guard !Task.isCancelled, let self, self.selection == [item.id], self.renamingID == nil,
        !self.isMutating
      else { return }
      self.beginRename()
    }
  }

  /// Double-click anywhere in a grid or filmstrip cell opens (even on the name:
  /// a double-click never renames).
  func cellDoubleClicked(_ item: FileItem) {
    slowClickRenameTask?.cancel()
    open([item.id])
  }

  /// Double-click in a SwiftUI list (grouped search results): opens.
  func primaryAction(_ ids: Set<FileItem.ID>) {
    slowClickRenameTask?.cancel()
    open(ids)
  }

  // MARK: Keyboard

  /// The pane the window's commands and keys go to.
  var isActivePane: Bool { window?.activePane === self }

  /// Arrow keys in the grid, the filmstrip and Quick Look: moves the single
  /// selection by `offset` items (↑↓ in the grid move a row of `offset`).
  /// Nothing selected starts at the first or the last item. A move past
  /// either end stays put, except ↓ above a shorter last row, which lands on
  /// the last item.
  func moveSelection(by offset: Int) {
    guard !items.isEmpty, offset != 0 else { return }
    let rows = selection.compactMap { index(of: $0) }
    guard let current = offset > 0 ? rows.max() : rows.min() else {
      selection = [items[offset > 0 ? 0 : items.count - 1].id]
      return
    }
    let next = Self.steppedRow(from: current, by: offset, count: items.count)
    if next != current { selection = [items[next].id] }
  }

  /// Shift+arrows in the grid and the filmstrip: the selection becomes the
  /// run from where it started to the item the move lands on, so moving back
  /// shrinks it. `offset` is a move like `moveSelection(by:)`'s.
  func extendSelection(by offset: Int) {
    guard !items.isEmpty, offset != 0 else { return }
    guard let ends = selectionRunEnds(towards: offset) else {
      moveSelection(by: offset)  // nothing selected: start at an end, as a plain arrow does
      return
    }
    let cursor = Self.steppedRow(from: ends.cursor, by: offset, count: items.count)
    selection = Set(Self.rows(ends.anchor, cursor).map { items[$0].id })
    selectionRun = SelectionRun(anchor: items[ends.anchor].id, cursor: items[cursor].id)
  }

  /// The rows of the run being grown. A selection made some other way (a
  /// click, a plain arrow) starts a new run at its far end against the
  /// direction of travel, so Shift+↓ under three selected items adds the next.
  private func selectionRunEnds(towards offset: Int) -> (anchor: Int, cursor: Int)? {
    if let run = selectionRun, let anchor = index(of: run.anchor),
      let cursor = index(of: run.cursor), selectionIsExactly(Self.rows(anchor, cursor))
    {
      return (anchor, cursor)
    }
    let rows = selection.compactMap { index(of: $0) }
    guard let first = rows.min(), let last = rows.max() else { return nil }
    return offset > 0 ? (first, last) : (last, first)
  }

  private func selectionIsExactly(_ rows: ClosedRange<Int>) -> Bool {
    selection.count == rows.count && rows.allSatisfy { selection.contains(items[$0].id) }
  }

  private static func rows(_ one: Int, _ other: Int) -> ClosedRange<Int> {
    min(one, other)...max(one, other)
  }

  /// Where a move of `offset` from `row` lands among `count` items: past
  /// either end it stays put, except ↓ above a shorter last row, which lands
  /// on the last item.
  static func steppedRow(from row: Int, by offset: Int, count: Int) -> Int {
    let next = row + offset
    if (0..<count).contains(next) { return next }
    if offset > 1, row / offset < (count - 1) / offset { return count - 1 }
    return row
  }
}

/// Both ends of a run of items grown with Shift and the arrow keys: `anchor`
/// stays where the run began, `cursor` follows the keys.
struct SelectionRun: Equatable {
  let anchor: FileItem.ID
  let cursor: FileItem.ID
}
