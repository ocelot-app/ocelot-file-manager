import AppKit

/// The list's columns, per folder: built from the
/// folder's ColumnLayout, a header menu to show or hide them, drag to reorder
/// (Name stays first), each width a share of the list's width; Permissions,
/// Where (search results) and typed plugin columns are drawn here.
extension FileTableView.Coordinator: NSMenuDelegate {
  /// A built-in column: its header, starting width and the field it sorts by.
  struct BuiltinColumn {
    let id: NSUserInterfaceItemIdentifier
    let title: String
    let width: CGFloat
    let minWidth: CGFloat
    /// nil: the column cannot be sorted by (Permissions, Where).
    let field: SortField?
  }
  static let builtinColumns: [BuiltinColumn] = [
    BuiltinColumn(
      id: .init(ColumnLayout.nameID), title: String(localized: "Name"), width: 320, minWidth: 160,
      field: .name
    ),
    // Wide enough for "> 999,99 GB" (a lower bound) at the large text size.
    BuiltinColumn(
      id: .init(ColumnLayout.sizeID), title: String(localized: "Size"), width: 110, minWidth: 70,
      field: .size),
    BuiltinColumn(
      id: .init(ColumnLayout.modifiedID), title: String(localized: "Date Modified"), width: 150,
      minWidth: 110,
      field: .dateModified),
    BuiltinColumn(
      id: .init(ColumnLayout.createdID), title: String(localized: "Date Created"), width: 150,
      minWidth: 110,
      field: .dateCreated),
    BuiltinColumn(
      id: .init(ColumnLayout.addedID), title: String(localized: "Date Added"), width: 150,
      minWidth: 110,
      field: .dateAdded),
    BuiltinColumn(
      id: .init(ColumnLayout.accessedID), title: String(localized: "Date Accessed"), width: 150,
      minWidth: 110,
      field: .dateAccessed),
    BuiltinColumn(
      id: .init(ColumnLayout.kindID), title: String(localized: "Kind"), width: 140, minWidth: 80,
      field: .kind),
    // Every Finder tag by name, colour tags included ("Red, Work").
    BuiltinColumn(
      id: .init(ColumnLayout.tagsID), title: String(localized: "Tags"), width: 140, minWidth: 60,
      field: .tags),
    BuiltinColumn(
      id: .init(ColumnLayout.ownerID), title: String(localized: "Owner"), width: 110,
      minWidth: 60, field: .owner),
    // "rwxr-xr-x" in a monospaced font.
    BuiltinColumn(
      id: .init(ColumnLayout.permissionsID), title: String(localized: "Permissions"), width: 100,
      minWidth: 80, field: nil),
    // Search results only: the folder each hit lives in.
    BuiltinColumn(
      id: whereColumnID, title: String(localized: "Where"), width: 220, minWidth: 80, field: nil),
  ]

  // MARK: Sync

  /// Name, the visible columns, and Where while searching.
  func desiredColumnIDs() -> [String] {
    var ids = [Self.nameColumnID.rawValue] + model.visibleColumns.map(\.id)
    if model.showsSearchResults { ids.append(Self.whereColumnID.rawValue) }
    return ids
  }

  /// Adds, removes and moves table columns until they match the layout.
  /// Widths come from the layout; the sort stays as it is.
  func syncColumns(_ table: NSTableView) {
    let wanted = desiredColumnIDs()
    var needsWidths = model.folderViewRevision != folderViewRevisionSnapshot
    folderViewRevisionSnapshot = model.folderViewRevision
    if table.tableColumns.map(\.identifier.rawValue) != wanted {
      needsWidths = true
      syncingColumns = true
      for column in table.tableColumns where !wanted.contains(column.identifier.rawValue) {
        table.removeTableColumn(column)
      }
      for id in wanted where table.column(withIdentifier: .init(id)) < 0 {
        if let column = makeColumn(id) { table.addTableColumn(column) }
      }
      for (index, id) in wanted.enumerated() {
        let from = table.column(withIdentifier: .init(id))
        if from >= 0, from != index { table.moveColumn(from, toColumn: index) }
      }
      syncingColumns = false
    }
    if needsWidths { layoutWidths(table) }
    if let size = table.tableColumn(withIdentifier: .init(ColumnLayout.sizeID)) {
      size.headerToolTip = model.folderSizesHint
    }
    if wanted != columnIDsSnapshot {
      let firstSync = columnIDsSnapshot.isEmpty
      columnIDsSnapshot = wanted
      // Changes to the model wait for the end of the view update.
      if !firstSync { Task { @MainActor [model] in model.columnLayoutChanged() } }
    }
    reloadIfPluginValuesChanged(table)
    redrawBadgesIfColumnsMoved(table)
  }

  private func makeColumn(_ id: String) -> NSTableColumn? {
    let column = NSTableColumn(identifier: .init(id))
    if let spec = Self.builtinColumns.first(where: { $0.id.rawValue == id }) {
      column.title = spec.title
      column.minWidth = spec.minWidth
      if spec.field != nil {
        column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
      }
      return column
    }
    guard id.hasPrefix(PaneModel.pluginColumnPrefix),
      let spec = model.pluginColumns.first(where: {
        PaneModel.pluginColumnPrefix + $0.id.rawValue == id
      })
    else { return nil }
    column.title = spec.title
    column.minWidth = Self.pluginColumnMinWidth
    column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
    return column
  }

  /// Plugin columns are never narrower than this.
  static let pluginColumnMinWidth: CGFloat = 40

  // MARK: Widths (shares of the list's width)

  /// Every column at its share of the visible width (never below its minimum).
  func layoutWidths(_ table: NSTableView) {
    guard let clip = table.enclosingScrollView?.contentView, clip.bounds.width > 0 else { return }
    laidOutWidth = clip.bounds.width
    let columns = table.tableColumns
    let widths = ColumnLayout.widths(
      shares: columns.map { share(for: $0.identifier.rawValue) },
      minimums: columns.map { Double($0.minWidth) }, available: Double(laidOutWidth))
    syncingColumns = true
    for (column, width) in zip(columns, widths) where abs(column.width - CGFloat(width)) >= 1 {
      column.width = CGFloat(width)
    }
    syncingColumns = false
  }

  /// The folder's share for the column, else its factory width as a share.
  private func share(for id: String) -> Double {
    if let share = model.columnLayout.share(for: id) { return share }
    let points =
      Self.builtinColumns.first { $0.id.rawValue == id }?.width
      ?? model.pluginColumns.first { PaneModel.pluginColumnPrefix + $0.id.rawValue == id }.map {
        CGFloat($0.width)
      }
      ?? Self.pluginColumnMinWidth
    return Double(points) / FolderViewSettings.factoryReferenceWidth
  }

  /// The pane or the window got wider or narrower: the columns follow.
  func observeWidth(_ clip: NSClipView) {
    clip.postsFrameChangedNotifications = true
    widthObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: clip,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let table = self.table, abs(clip.bounds.width - self.laidOutWidth) >= 1
        else { return }
        self.layoutWidths(table)
      }
    }
  }

  func stopObservingWidth() {
    if let widthObserver { NotificationCenter.default.removeObserver(widthObserver) }
    widthObserver = nil
  }

  private func reloadIfPluginValuesChanged(_ table: NSTableView) {
    let values = model.pluginColumnValues
    guard values != valuesSnapshot else { return }
    valuesSnapshot = values
    let visible = table.rows(in: table.visibleRect)
    guard visible.length > 0 else { return }
    table.reloadData(
      forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
      columnIndexes: IndexSet(0..<table.numberOfColumns))
  }

  /// Moving a column changes no value, but it can change whose badge is on the
  /// icons, and those are drawn in the Name cells.
  private func redrawBadgesIfColumnsMoved(_ table: NSTableView) {
    let badgeColumns = model.visiblePluginColumns.filter(\.isBadge).map(\.id)
    guard badgeColumns != badgeColumnsSnapshot else { return }
    badgeColumnsSnapshot = badgeColumns
    reloadVisibleRows(table, column: Self.nameColumnID)
  }

  // MARK: Header menu

  func makeHeaderMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false  // the folder-view commands carry their own enabled state
    menu.delegate = self
    return menu
  }

  /// Built afresh on every opening: built-ins, then each plugin's columns
  /// under its name, then the folder-view commands. Name is not listed (always shown).
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let columns = model.columnLayout.ordered(model.availableColumns)
    for column in columns where column.group == nil { menu.addItem(menuItem(for: column)) }
    var groups: [String] = []
    for group in columns.compactMap(\.group) where !groups.contains(group) { groups.append(group) }
    for group in groups {
      menu.addItem(.separator())
      menu.addItem(.sectionHeader(title: group))
      for column in columns where column.group == group { menu.addItem(menuItem(for: column)) }
    }
    menu.addItem(.separator())
    for id in [CommandID.resetFolderView, .applyViewToAllFolders] {
      let item = NSMenuItem(
        title: registry.title(for: id), action: #selector(folderViewCommandClicked(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = id.rawValue
      item.isEnabled = registry.isEnabled(id, pane: model)
      menu.addItem(item)
    }
  }

  private func menuItem(for column: ColumnLayout.Column) -> NSMenuItem {
    let item = NSMenuItem(
      title: column.title, action: #selector(toggleColumnClicked(_:)), keyEquivalent: "")
    item.target = self
    item.state = model.columnLayout.isVisible(column) ? .on : .off
    item.representedObject = column.id
    return item
  }

  @objc func toggleColumnClicked(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
      let column = model.availableColumns.first(where: { $0.id == id })
    else { return }
    model.toggleColumn(column)
  }

  @objc func folderViewCommandClicked(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String else { return }
    registry.perform(CommandID(raw), pane: model)
  }

  // MARK: Reorder and resize

  /// Name stays first: it cannot move, and nothing can move in front of it.
  func tableView(
    _ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int
  ) -> Bool {
    columnIndex != 0 && newColumnIndex != 0
  }

  func tableViewColumnDidMove(_ notification: Notification) {
    guard !syncingColumns, let table else { return }
    let ids = table.tableColumns.map(\.identifier.rawValue).filter {
      $0 != Self.whereColumnID.rawValue
    }
    model.setColumnOrder(ids)
    columnIDsSnapshot = table.tableColumns.map(\.identifier.rawValue)
  }

  /// The user dragged a column's edge: the folder keeps that column's new share.
  func tableViewColumnDidResize(_ notification: Notification) {
    guard !syncingColumns, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
      column.identifier != Self.whereColumnID, laidOutWidth > 0
    else { return }
    let id = column.identifier.rawValue
    model.setColumnShares(
      ColumnLayout.shares(widths: [id: Double(column.width)], available: Double(laidOutWidth)))
  }

  // MARK: Cells

  /// "rw-r--r--"; "—" where the mode was not read (archives, search results).
  static func permissionsText(_ item: FileItem) -> String {
    item.posixMode.map { POSIXMode(rawValue: $0).symbolic } ?? "—"
  }

  /// The folder of a search hit, with ~ for the home folder.
  static func whereText(_ item: FileItem) -> String {
    let folder = item.url.deletingLastPathComponent()
    guard folder.isFileURL else {
      return ArchiveURL.isArchiveURL(folder) ? ArchiveURL.name(of: folder) : folder.path
    }
    return (folder.path as NSString).abbreviatingWithTildeInPath
  }

  /// Text, badge, number, size or date — formatted by the column's declared type.
  func configurePluginCell(_ cell: NSTableCellView, column: ColumnID, item: FileItem) {
    let type = model.pluginColumns.first { $0.id == column }?.type ?? .text
    let value = model.pluginValue(column, for: item) ?? .empty
    cell.imageView?.image = nil
    // Numbers line up on the side away from the text, as the Size column does.
    let numberSide: NSTextAlignment =
      cell.userInterfaceLayoutDirection == .rightToLeft ? .left : .right
    cell.textField?.alignment = (type == .number || type == .size) ? numberSide : .natural
    switch value {
    case .badge(let symbol, let color):
      cell.textField?.stringValue = ""
      cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      cell.imageView?.contentTintColor = NSColor(TagColors.color(for: color))
    default:
      cell.textField?.stringValue = Self.pluginText(value, type: type)
    }
  }

  static func pluginText(_ value: ColumnValue, type: ColumnType) -> String {
    switch value {
    case .text(let text): return text
    case .number(let number) where type == .size:
      guard let bytes = Int64(exactly: number.rounded()) else { return "—" }
      return Formatters.fileSize.string(fromByteCount: bytes)
    case .number(let number): return number.formatted()
    case .date(let date): return Formatters.dateTime.string(from: date)
    case .badge, .empty: return ""
    }
  }
}
