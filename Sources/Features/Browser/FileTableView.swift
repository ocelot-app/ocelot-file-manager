import AppKit
import SwiftUI

/// The NSTableView-backed list (fast with tens of thousands of rows), living
/// behind the same PaneModel as the rest of the browser. Native row selection,
/// sorting, inline rename, type-to-select, drag out, drop onto folder rows and
/// context menus (SwiftUI menus hosted through NSHostingMenu).
struct FileTableView: NSViewRepresentable {
  @Bindable var model: PaneModel
  let registry: CommandRegistry
  var listSize: AppSettings.ListSize = .medium
  /// The column ids the list should show; passed in so SwiftUI calls
  /// `updateNSView` when the folder's columns change (FileTableView+Columns).
  var columnIDs: [String] = []
  /// Bumped when a folder's view is applied: widths are laid out again.
  var folderViewRevision = 0

  func makeCoordinator() -> Coordinator { Coordinator(model: model, registry: registry) }

  func makeNSView(context: Context) -> NSScrollView {
    let table = FileNSTableView()
    table.coordinatorHandle = context.coordinator
    context.coordinator.table = table
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    table.allowsMultipleSelection = true
    table.allowsEmptySelection = true
    table.allowsColumnReordering = true
    table.allowsColumnResizing = true
    table.usesAlternatingRowBackgroundColors = true
    table.style = .plain
    // Widths are shares of the list's width, laid out by the coordinator (FileTableView+Columns).
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.target = context.coordinator
    table.doubleAction = #selector(Coordinator.doubleClicked(_:))
    table.registerForDraggedTypes([
      .fileURL, NSPasteboard.PasteboardType(DragDrop.pathsType.identifier),
    ])
    table.setDraggingSourceOperationMask(DragDrop.ownOperations, forLocal: true)
    table.setDraggingSourceOperationMask(.copy, forLocal: false)

    // columns are added by `syncColumns`
    table.headerView?.menu = context.coordinator.makeHeaderMenu()

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = true
    context.coordinator.observeScrolling(scroll.contentView)
    context.coordinator.observeWidth(scroll.contentView)
    context.coordinator.apply(force: true)
    return scroll
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.stopObservingScrolling()
    coordinator.stopObservingWidth()
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.model = model
    context.coordinator.listSize = listSize
    context.coordinator.apply(force: false)
  }

  // MARK: Coordinator

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate
  {
    static let whereColumnID = NSUserInterfaceItemIdentifier("where")

    var model: PaneModel
    let registry: CommandRegistry
    weak var table: FileNSTableView?
    var listSize: AppSettings.ListSize = .medium
    private var listSizeSnapshot: AppSettings.ListSize?
    /// The pane's icon revision last drawn: a change redraws the rows on screen.
    private var drawnIconRevision = 0

    private(set) var items: [FileItem] = []
    private var itemsVersion = -1
    private(set) var rowByID: [FileItem.ID: Int] = [:]
    private var selectionSnapshot: Set<FileItem.ID> = []
    /// The sort the header shows: a column id and its direction.
    private var sortSnapshot: (key: String, ascending: Bool)?
    private var cutSnapshot: Set<String> = []
    private var sizeTickSnapshot = -1
    private var scrollObserver: NSObjectProtocol?
    private var visibleReportTask: Task<Void, Never>?
    /// Scrolling settles for this long before the visible folders are reported:
    /// a fast scroll must not start and cancel a walk per frame.
    static let visibleReportDelay: Duration = .milliseconds(150)
    var editingRow: Int?
    /// Collects the rows of a drag while AppKit asks for them one at a time.
    var promisedDrag: PromisedDrag?
    /// The ids the table showed after the last sync (FileTableView+Columns).
    var columnIDsSnapshot: [String] = []
    /// True while `syncColumns` moves columns itself: the move / resize callbacks must not store that.
    var syncingColumns = false
    var valuesSnapshot: [ColumnID: [String: ColumnValue]] = [:]
    /// The badge columns in the order last drawn: the first one's badge is on the icons.
    var badgeColumnsSnapshot: [ColumnID] = []
    /// The folder view whose widths the columns have (FileTableView+Columns).
    var folderViewRevisionSnapshot = -1
    /// The list width the columns were last laid out for.
    var laidOutWidth: CGFloat = 0
    var widthObserver: NSObjectProtocol?
    /// True while the table is being updated FROM the model: AppKit's selection
    /// and sort callbacks must not write that same state back.
    private var applyingModelState = false
    static let nameColumnID = NSUserInterfaceItemIdentifier(ColumnLayout.nameID)
    static let sizeColumnID = NSUserInterfaceItemIdentifier(ColumnLayout.sizeID)

    init(model: PaneModel, registry: CommandRegistry) {
      self.model = model
      self.registry = registry
    }

    /// Pushes model state into the table; cheap when nothing changed (each
    /// step compares a snapshot first).
    func apply(force: Bool) {
      guard let table else { return }
      if listSize != listSizeSnapshot {
        listSizeSnapshot = listSize
        table.rowHeight = listSize.rowHeight
        // Cells are re-created per list size (their identifier includes it).
        reloadAllRows(table)
      }
      if model.iconRevision != drawnIconRevision {
        drawnIconRevision = model.iconRevision
        reloadVisibleRows(table, column: Self.nameColumnID)
      }
      if force || model.itemsVersion != itemsVersion { applyItems(table) }
      applySort(table, force: force)
      syncColumns(table)
      if model.selection != selectionSnapshot { applySelection(table) }
      applyCutState(table)
      if model.folderSizeTick != sizeTickSnapshot {
        sizeTickSnapshot = model.folderSizeTick
        reloadVisibleRows(table, column: Self.sizeColumnID)
      }
      if let renaming = model.renamingID, let row = rowByID[renaming], editingRow != row {
        beginEditing(row: row)
      }
    }

    private func applyItems(_ table: NSTableView) {
      itemsVersion = model.itemsVersion
      items = model.items
      // A repeated id (a provider that lists an item twice) keeps its first row, as the model does.
      rowByID = Dictionary(
        items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
      reloadAllRows(table)
      selectionSnapshot = []  // re-apply after reload
      scheduleVisibleReport()
    }

    private func applySort(_ table: NSTableView, force: Bool) {
      let sort = headerSort
      guard force || sortSnapshot?.key != sort.key || sortSnapshot?.ascending != sort.ascending
      else { return }
      sortSnapshot = sort
      applyingModelState = true
      table.sortDescriptors = [NSSortDescriptor(key: sort.key, ascending: sort.ascending)]
      applyingModelState = false
    }

    private func applySelection(_ table: NSTableView) {
      selectionSnapshot = model.selection
      let indexes = IndexSet(model.selection.compactMap { rowByID[$0] })
      applyingModelState = true
      table.selectRowIndexes(indexes, byExtendingSelection: false)
      applyingModelState = false
      if let first = indexes.first, !NSLocationInRange(first, table.rows(in: table.visibleRect)) {
        table.scrollRowToVisible(first)
      }
    }

    /// Cut items are drawn dimmed: the rows on screen redraw when the cut changes.
    private func applyCutState(_ table: NSTableView) {
      let cut = model.clipboard.activeCutPaths
      guard cut != cutSnapshot else { return }
      cutSnapshot = cut
      table.reloadData(
        forRowIndexes: rowsToRedraw(table), columnIndexes: IndexSet(0..<table.numberOfColumns))
    }

    /// The rows on screen but the one being renamed: reloading any cell of it
    /// makes the table first responder, which ends the edit and gives the file
    /// the half-typed name. That row catches up in `redrawEditedRow`.
    func rowsToRedraw(_ table: NSTableView) -> IndexSet {
      let visible = table.rows(in: table.visibleRect)
      var rows = IndexSet(integersIn: visible.location..<(visible.location + visible.length))
      if let editingRow { rows.remove(editingRow) }
      return rows
    }

    // MARK: Visible rows (folder sizes are measured for these only)

    func observeScrolling(_ clip: NSClipView) {
      clip.postsBoundsChangedNotifications = true
      scrollObserver = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: clip,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.scheduleVisibleReport() }
      }
    }

    func stopObservingScrolling() {
      if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
      scrollObserver = nil
      visibleReportTask?.cancel()
    }

    private func scheduleVisibleReport() {
      visibleReportTask?.cancel()
      visibleReportTask = Task { [weak self] in
        try? await Task.sleep(for: Self.visibleReportDelay)
        guard !Task.isCancelled, let self, let table = self.table else { return }
        let range = table.rows(in: table.visibleRect)
        let lower = max(0, range.location)
        let upper = min(self.items.count, range.location + range.length)
        self.model.visibleItemsChanged(lower < upper ? Array(self.items[lower..<upper]) : [])
      }
    }

    /// Redraws one column of the rows on screen (folder sizes landing, badges changing).
    func reloadVisibleRows(_ table: NSTableView, column: NSUserInterfaceItemIdentifier) {
      let rows = rowsToRedraw(table)
      guard !rows.isEmpty,
        let columnIndex = table.tableColumns.firstIndex(where: { $0.identifier == column })
      else { return }
      table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: columnIndex))
    }

    /// `reloadData` destroys the cells, including a field editor in flight: the
    /// rename then re-enters on the next pass (`editingRow` is reset), and
    /// AppKit's selection-changed callback must not write back to the model.
    private func reloadAllRows(_ table: NSTableView) {
      editingRow = nil
      applyingModelState = true
      table.reloadData()
      applyingModelState = false
    }

    // MARK: Data source

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard let tableColumn, row < items.count else { return nil }
      let item = items[row]
      let cell = dequeue(tableView, tableColumn.identifier)
      cell.textField?.font = .systemFont(ofSize: listSize.fontSize)
      let dimmed = cutSnapshot.contains(item.id)
      switch tableColumn.identifier.rawValue {
      case ColumnLayout.nameID:
        cell.imageView?.image = IconProvider.icon(for: item)
        (cell as? NameCellView)?.showName(item.name, fontSize: listSize.fontSize)
        cell.textField?.alignment = .natural
        (cell as? NameCellView)?.dots.tags = TagColors.colorTags(item.tagNames)
        (cell as? NameCellView)?.setBadge(model.badge(for: item))
      case let id where id.hasPrefix(PaneModel.pluginColumnPrefix):
        configurePluginCell(
          cell, column: ColumnID(String(id.dropFirst(PaneModel.pluginColumnPrefix.count))),
          item: item)
      case ColumnLayout.sizeID:
        cell.textField?.stringValue = model.sizeText(for: item)
        // Sizes line up on the side away from the text: right, or left when the layout is right-to-left.
        cell.textField?.alignment =
          tableView.userInterfaceLayoutDirection == .rightToLeft ? .left : .right
      case ColumnLayout.modifiedID:
        cell.textField?.stringValue = Formatters.modified(of: item)
      case ColumnLayout.tagsID:
        cell.textField?.stringValue = SortSpec.tagsText(FinderTags.textTags(item.tagNames))
      case ColumnLayout.createdID:
        cell.textField?.stringValue = Formatters.date(item.created)
      case ColumnLayout.addedID:
        cell.textField?.stringValue = Formatters.date(item.details.added)
      case ColumnLayout.accessedID:
        cell.textField?.stringValue = Formatters.date(item.details.accessed)
      case ColumnLayout.ownerID:
        cell.textField?.stringValue = item.details.owner ?? "—"
      case ColumnLayout.permissionsID:
        cell.textField?.stringValue = Self.permissionsText(item)
        cell.textField?.font = .monospacedSystemFont(ofSize: listSize.fontSize, weight: .regular)
      case Self.whereColumnID.rawValue:
        cell.textField?.stringValue = Self.whereText(item)
      default:
        cell.textField?.stringValue = item.kindDescription
      }
      cell.alphaValue = (dimmed || item.isBrokenLink) ? 0.5 : 1
      cell.textField?.textColor =
        tableColumn.identifier == Self.nameColumnID ? .labelColor : .secondaryLabelColor
      return cell
    }

    func tableView(
      _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
    ) -> String? {
      row < items.count ? items[row].name : nil
    }

    // MARK: Selection & sorting

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !applyingModelState, let table else { return }
      let ids = Set(table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].id : nil })
      selectionSnapshot = ids
      if ids != model.selection { model.selection = ids }
    }

    /// The model's sort as a header column: a plugin column's, or a built-in field's.
    private var headerSort: (key: String, ascending: Bool) {
      if let plugin = model.pluginSort {
        return (PaneModel.pluginColumnPrefix + plugin.column.rawValue, plugin.ascending)
      }
      let key =
        Self.builtinColumns.first { $0.field == model.sortSpec.field }?.id.rawValue
        ?? ColumnLayout.nameID
      return (key, model.sortSpec.ascending)
    }

    /// A click on a column title: the folder keeps the new sort.
    func tableView(
      _ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
    ) {
      guard !applyingModelState, let descriptor = tableView.sortDescriptors.first,
        let key = descriptor.key
      else { return }
      sortSnapshot = (key, descriptor.ascending)
      if key.hasPrefix(PaneModel.pluginColumnPrefix) {
        model.pluginSort = (
          ColumnID(String(key.dropFirst(PaneModel.pluginColumnPrefix.count))), descriptor.ascending
        )
        model.folderViewDidChange()
        return
      }
      guard let field = Self.builtinColumns.first(where: { $0.id.rawValue == key })?.field else {
        return
      }
      if model.pluginSort != nil { model.pluginSort = nil }
      let spec = SortSpec(
        field: field, ascending: descriptor.ascending, dirsFirst: model.sortSpec.dirsFirst)
      if spec != model.sortSpec { model.sortSpec = spec }
      model.folderViewDidChange()
    }
  }
}
