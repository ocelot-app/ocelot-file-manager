import Foundation

/// Sorting off the main actor; stale results are dropped by `resortGeneration`.
extension PaneModel {
  // MARK: Sorting

  func setSort(field: SortField) {
    var spec = sortSpec
    if spec.field == field {
      spec.ascending.toggle()
    } else {
      spec.field = field
      spec.ascending = true
    }
    if pluginSort != nil { pluginSort = nil }
    sortSpec = spec
    folderViewDidChange()
  }

  func toggleSortDirection() {
    if let sort = pluginSort {
      pluginSort = (sort.column, !sort.ascending)
    } else {
      sortSpec.ascending.toggle()
    }
    folderViewDidChange()
  }

  func toggleFoldersFirst() {
    sortSpec.dirsFirst.toggle()
    AppSettings.foldersFirst = sortSpec.dirsFirst
  }

  /// Re-sort off the main actor (30k items take ~300 ms); stale results are
  /// dropped by `resortGeneration` (bumped here and by every finished load).
  func resort() {
    guard !resortDeferred else { return }
    resortGeneration &+= 1
    let generation = resortGeneration
    let spec = sortSpec
    let source = showsSearchResults ? searchResults : rawItems
    let pluginSort = self.pluginSort
    let snapshot = pluginSort.flatMap { pluginColumnValues[$0.column] } ?? [:]
    let knownSizes = folderSizesForSorting(source)
    Task { [weak self] in
      let sorted = await Task.detached(priority: .userInitiated) {
        Self.sorted(
          source, by: spec, folderSizes: knownSizes, pluginSort: pluginSort, values: snapshot)
      }.value
      guard let self, generation == self.resortGeneration else { return }
      self.items = self.visibleItems(sorted)
    }
  }

  /// New values for the sort column landed on their own (a plugin's, folder
  /// sizes): the new order waits for the end of a rename, because moving the
  /// rows rebuilds the list and drops the name typed so far.
  func resortForNewValues() {
    guard renamingID == nil else {
      resortDeferredByRename = true
      return
    }
    resort()
  }

  func applyDeferredResortIfNeeded() {
    guard resortDeferredByRename else { return }
    resortDeferredByRename = false
    resort()
  }

  /// The listing the views show: the sorted items, narrowed by an attachment's filter.
  func visibleItems(_ sorted: [FileItem]) -> [FileItem] {
    attachment?.visibleItems(sorted, in: self) ?? sorted
  }

  /// Plugin column: stable sort of the cached snapshot, missing/empty values last.
  nonisolated static func sorted(
    _ source: [FileItem], by spec: SortSpec,
    folderSizes: [FileItem.ID: Int64],
    pluginSort: (column: ColumnID, ascending: Bool)?,
    values: [String: ColumnValue]
  ) -> [FileItem] {
    let base = spec.sorted(source, folderSizes: folderSizes)
    guard let pluginSort else { return base }
    func key(_ item: FileItem) -> ColumnValue? {
      guard let value = values[item.id], !value.isEmpty else { return nil }
      return value
    }
    return base.sorted { a, b in
      switch (key(a), key(b)) {
      case (nil, _): return false
      case (_, nil): return true
      case (let x?, let y?):
        let order = x.compare(y)  // numbers and dates by value
        if order == .orderedSame { return false }
        return pluginSort.ascending ? order == .orderedAscending : order == .orderedDescending
      }
    }
  }
}
