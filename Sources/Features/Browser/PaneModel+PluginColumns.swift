import Foundation

/// Plugin columns: one batched call per (listing, column), never
/// per row and never in `body`. Values land asynchronously; stale batches are
/// dropped by `columnGeneration`.
extension PaneModel {
  /// Active plugin columns under their qualified ids (`<plugin>/<column>`), in catalog order.
  var pluginColumns: [ColumnSpec] { plugins?.activeColumns.map(\.spec) ?? [] }

  func pluginValue(_ column: ColumnID, for item: FileItem) -> ColumnValue? {
    pluginColumnValues[column]?[item.id]
  }

  /// The one badge an icon has room for: from the first badge column, in the
  /// order the list shows them, that has a value for `item`, so the user picks
  /// the plugin that wins by dragging its column. An attachment's badge comes
  /// before it, then (while searching) a hit found inside the document.
  func badge(for item: FileItem) -> (symbol: String, color: String)? {
    if let badge = attachment?.badge(for: item, in: self) { return badge }
    if let source = matchSource(for: item), source != .name {
      return ("doc.text.magnifyingglass", source == .both ? "accent" : "gray")
    }
    for column in visiblePluginColumns where column.isBadge {
      if case .badge(let symbol, let color)? = pluginValue(column.id, for: item) {
        return (symbol, color)
      }
    }
    return nil
  }

  func refreshPluginColumns() {
    guard let plugins, !isRetired else { return }
    columnGeneration &+= 1
    let generation = columnGeneration
    let shown = Set(visibleColumns.map(\.id))
    let columns = plugins.activeColumns.filter {
      shown.contains(Self.pluginColumnPrefix + $0.qualifiedID.rawValue)
    }  // a hidden column is not asked at all
    requestedPluginColumns = Set(columns.map(\.qualifiedID))
    let activeIDs = requestedPluginColumns
    pluginColumnValues = pluginColumnValues.filter { activeIDs.contains($0.key) }
    for task in columnTasks.values { task.cancel() }
    columnTasks = [:]
    if let sort = pluginSort, !activeIDs.contains(sort.column) { pluginSort = nil }
    // plugins see real paths only
    guard !columns.isEmpty, !showsSearchResults, currentURL.isFileURL else { return }
    let items = rawItems.map { PluginCatalog.ColumnItem(path: $0.url.path, mtime: $0.modified) }
    let context = CommandContext(
      selectionPaths: [], directoryPath: currentURL.path, paneID: id.uuidString)
    for column in columns {
      let id = column.qualifiedID
      columnTasks[id] = Task { [weak self] in
        let values = await plugins.columnValues(column, items: items, context: context)
        guard let self, generation == self.columnGeneration, !Task.isCancelled else { return }
        self.pluginColumnValues[id] = values
        if self.pluginSort?.column == id { self.resortForNewValues() }
      }
    }
  }
}
