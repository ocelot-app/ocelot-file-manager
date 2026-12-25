import Foundation

/// The list's columns, per folder: what can be
/// shown, what is, and what a change of the folder's ColumnLayout means — read what the
/// visible columns need (modes, owners, dates), ask plugins only for columns on screen,
/// never stay sorted by a column that is gone.
extension PaneModel {
  /// A plugin column's id in the list and in folder settings is this plus
  /// its qualified id; the same prefix as qualified commands.
  static let pluginColumnPrefix = PluginCatalog.qualifiedPrefix

  /// Every column the list can show besides Name: built-ins, then the active plugins' columns.
  var availableColumns: [ColumnLayout.Column] {
    let pluginColumns = (plugins?.activeColumns ?? []).map { entry in
      ColumnLayout.Column(
        id: Self.pluginColumnPrefix + entry.qualifiedID.rawValue, title: entry.declared.title,
        group: entry.plugin.manifest.name, defaultVisible: entry.declared.defaultVisible)
    }
    return ColumnLayout.builtins + pluginColumns
  }

  /// The columns after Name, in the order the list shows them.
  var visibleColumns: [ColumnLayout.Column] {
    columnLayout.visibleColumns(among: availableColumns)
  }

  /// Plugin columns on screen, in the order the list shows them: only these
  /// are asked for values, and the first one with a badge puts it on the icon.
  var visiblePluginColumns: [ColumnSpec] {
    let specs = Dictionary(
      pluginColumns.map { (Self.pluginColumnPrefix + $0.id.rawValue, $0) },
      uniquingKeysWith: { first, _ in first })
    return visibleColumns.compactMap { specs[$0.id] }
  }

  /// What the next listing reads besides the basics: only what a visible column shows.
  var listingOptions: ListingOptions {
    let shown = Set(visibleColumns.map(\.id))
    return ListingOptions(
      includeModes: shown.contains(ColumnLayout.permissionsID),
      includeOwners: shown.contains(ColumnLayout.ownerID),
      includeAddedDates: shown.contains(ColumnLayout.addedID),
      includeAccessDates: shown.contains(ColumnLayout.accessedID))
  }

  // MARK: Changes

  func toggleColumn(_ column: ColumnLayout.Column) {
    columnLayout.toggle(column)
    columnLayoutChanged()
    folderViewDidChange()
  }

  /// The user dragged a column to another place.
  func setColumnOrder(_ ids: [String]) {
    columnLayout.setOrder(ids)
    folderViewDidChange()
  }

  /// The user resized a column: every column's share of the list's width.
  func setColumnShares(_ shares: [String: Double]) {
    columnLayout.setShares(shares)
    folderViewDidChange()
  }

  /// The columns changed — by the user, or another folder's view was applied
  /// (the list also calls this when it sees the change). Turning on a column
  /// whose values the last listing did not read (Permissions, Owner, Date
  /// Added, Date Accessed) re-lists once; plugin columns that appeared are
  /// asked for values; a hidden sort column gives way to Name.
  func columnLayoutChanged() {
    if listingOptions != lastListingOptions, currentURL.isFileURL { load(silent: true) }
    let shownPlugins = Set(visiblePluginColumns.map(\.id))
    if shownPlugins != requestedPluginColumns { refreshPluginColumns() }
    reconcileSortWithColumns()
  }

  /// Never sorted by a column that is not shown.
  func reconcileSortWithColumns() {
    let shown = Set(visibleColumns.map(\.id))
    if let sort = pluginSort, !shown.contains(Self.pluginColumnPrefix + sort.column.rawValue) {
      pluginSort = nil
    }
    if let column = Self.columnID(for: sortSpec.field), !shown.contains(column) {
      sortSpec = SortSpec(field: .name, ascending: true, dirsFirst: sortSpec.dirsFirst)
    }
  }

  /// The column a built-in sort field belongs to; Name has none (it cannot be hidden).
  static func columnID(for field: SortField) -> String? {
    switch field {
    case .name: return nil
    case .size: return ColumnLayout.sizeID
    case .dateModified: return ColumnLayout.modifiedID
    case .kind: return ColumnLayout.kindID
    case .tags: return ColumnLayout.tagsID
    case .dateCreated: return ColumnLayout.createdID
    case .dateAdded: return ColumnLayout.addedID
    case .dateAccessed: return ColumnLayout.accessedID
    case .owner: return ColumnLayout.ownerID
    }
  }
}
