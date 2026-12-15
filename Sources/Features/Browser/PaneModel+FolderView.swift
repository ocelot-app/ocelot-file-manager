import Foundation

/// Every folder's own view: the folder about to
/// be listed brings its view mode, icon size, sort and columns; a change the
/// user makes here is kept for this folder; "Apply to All Folders…" makes it
/// the default for every folder. Search results are not a folder: what
/// changes while searching is dropped when the search ends.
extension PaneModel {
  /// What the pane shows now, as a folder view.
  var currentFolderView: FolderView {
    let sortField =
      pluginSort.map { Self.pluginColumnPrefix + $0.column.rawValue } ?? sortSpec.field.rawValue
    return FolderView(
      mode: viewMode.rawValue, iconSide: Double(iconSide), sortField: sortField,
      ascending: pluginSort?.ascending ?? sortSpec.ascending, columns: columnLayout.state)
  }

  /// The user changed the view, sort or columns: the folder keeps them.
  func folderViewDidChange() {
    guard let folderViews, !showsSearchResults else { return }
    hasOwnFolderView = true
    folderViews.remember(currentFolderView, for: currentURL, from: self)
  }

  /// Shows `view` — the folder's own or the default — without storing anything.
  func applyFolderView(_ view: FolderView, isOwn: Bool) {
    applyFolderViewState(view, isOwn: isOwn)
    columnLayoutChanged()
  }

  /// Before a listing: the folder's view, once per folder (reloads keep what is shown).
  func applyFolderViewIfNeeded(for url: URL, generation: Int) async {
    guard let folderViews else { return }
    let key = FolderViewSettings.key(for: url)
    guard key != appliedFolderKey else { return }
    let found = await folderViews.view(for: url)
    guard generation == loadGeneration else { return }
    appliedFolderKey = key
    resortDeferred = true
    defer { resortDeferred = false }
    applyFolderViewState(found.view, isOwn: found.isOwn)
    reconcileSortWithColumns()
  }

  /// "Reset This Folder to Default".
  var canResetFolderView: Bool { folderViews != nil && hasOwnFolderView && !showsSearchResults }

  func resetFolderView() {
    guard canResetFolderView, let folderViews else { return }
    folderViews.forget(currentURL)
  }

  /// "Apply to All Folders…", after the user confirmed.
  var canApplyViewToAllFolders: Bool { folderViews != nil && !showsSearchResults }

  func applyViewToAllFolders() {
    guard canApplyViewToAllFolders, let folderViews else { return }
    folderViews.applyToAllFolders(currentFolderView)
  }

  /// A search ended in place: the folder's own view comes back.
  func restoreFolderViewAfterSearch() {
    guard let folderViews else { return }
    let url = currentURL
    let generation = loadGeneration
    Task {
      let found = await folderViews.view(for: url)
      guard generation == self.loadGeneration, !self.showsSearchResults else { return }
      self.applyFolderView(found.view, isOwn: found.isOwn)
    }
  }

  // MARK: Applying

  private func applyFolderViewState(_ view: FolderView, isOwn: Bool) {
    hasOwnFolderView = isOwn
    let mode = ViewMode(rawValue: view.mode) ?? .list
    let side = view.iconSide > 0 ? CGFloat(view.iconSide) : mode.defaultIconSide
    switchView(to: mode, iconSide: side)
    columnLayout.replace(with: view.columns)
    applySort(field: view.sortField, ascending: view.ascending)
    folderViewRevision &+= 1
  }

  /// A plugin column sorts on top of Name; an unknown field sorts by Name.
  private func applySort(field: String, ascending: Bool) {
    if field.hasPrefix(Self.pluginColumnPrefix) {
      sortSpec = SortSpec(field: .name, ascending: true, dirsFirst: sortSpec.dirsFirst)
      pluginSort = (ColumnID(String(field.dropFirst(Self.pluginColumnPrefix.count))), ascending)
      return
    }
    if pluginSort != nil { pluginSort = nil }
    sortSpec = SortSpec(
      field: SortField(rawValue: field) ?? .name, ascending: ascending,
      dirsFirst: sortSpec.dirsFirst)
  }
}
