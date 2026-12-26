import Foundation

/// What Properties shows: the pane's selection, or a sidebar row after
/// Properties in its menu. The user's last choice wins.
extension WindowState {
  /// Properties on a row of the sidebar tree: the panel opens, or switches to it.
  func showProperties(of subject: TreeSubject) {
    inspectedRow = subject
    inspectorPresented = true
    sidebar?.readFacts(of: subject)
  }

  /// Properties in the pane's own menu while the panel shows a sidebar row:
  /// the panel comes back to the pane instead of closing. False when it
  /// shows the pane already.
  func takePropertiesFromRow() -> Bool {
    guard inspectedRow != nil else { return false }
    inspectedRow = nil
    return true
  }

  /// The user chose something in the pane: Properties show the last choice.
  /// Written only when it changes, or every view reading it would redraw.
  func propertiesFollowPane() {
    if inspectedRow != nil { inspectedRow = nil }
  }

  /// An item was renamed in Ocelot: the panel keeps showing it.
  func itemRenamed(from old: URL, to new: URL) {
    sidebar?.itemRenamed(from: old, to: new)
    guard let row = inspectedRow, row.item.url.isFileURL,
      let moved = FSIdentity.path(row.item.url.path, movedFrom: old.path, to: new.path)
    else { return }
    let subject = TreeSubject(
      item: row.item.renamed(to: URL(fileURLWithPath: moved, isDirectory: row.item.isDirectory)),
      entry: row.entry == row.item.url ? URL(fileURLWithPath: moved, isDirectory: true) : row.entry,
      role: row.role)
    showProperties(of: subject)
  }

  /// A command here reports what it did to the row's item; another app does
  /// not. The folder holding it is watched while the panel shows the row, a
  /// share excepted: opening one could wait for the server.
  func watchInspectedRow() {
    inspectedRowCheck?.cancel()
    inspectedRowWatcher = nil
    guard let row = inspectedRow, let holder = row.holder, !MountTable.shared.isNetwork(holder)
    else { return }
    inspectedRowWatcher = DirectoryPathWatcher(url: holder) { [weak self] _ in
      Task { @MainActor [weak self] in self?.checkInspectedRow() }
    }
  }

  private func checkInspectedRow() {
    inspectedRowCheck?.cancel()
    inspectedRowCheck = Task { [weak self] in
      // A command of ours is still on its way to say what it did (a rename
      // gives the row its new name): judge the folder after it.
      repeat {
        try? await Task.sleep(for: DirectoryWatcher.debounce)
      } while !Task.isCancelled && self?.activePane.isMutating == true
      guard !Task.isCancelled, let self, let row = self.inspectedRow else { return }
      let url = row.item.url
      let isThere = await Task.detached(priority: .utility) {
        FSIdentity.Fingerprint.of(url) != nil
      }.value
      guard !Task.isCancelled else { return }
      if isThere {
        self.sidebar?.readFacts(of: row)
      } else {
        self.propertiesFollowPane()
      }
    }
  }
}
