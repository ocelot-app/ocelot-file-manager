import Foundation
import Observation

/// The list's columns, per folder: which are
/// shown, in what order, and each one's share of the list's width. Every
/// pane holds its own, filled from the folder it shows (FolderViewSettings);
/// changes go back there through the pane. Name is always shown and always
/// first; everything else — built-in or a plugin's — can be hidden from the
/// header's context menu.
@MainActor
@Observable
final class ColumnLayout {
  struct Column: Equatable, Identifiable {
    /// Built-ins use their own id ("size"); plugin columns "plugin:<plugin id>/<column id>".
    let id: String
    let title: String
    /// The plugin's name for plugin columns (their section in the menu).
    let group: String?
    let defaultVisible: Bool
  }

  // Built-in column ids, stored in each folder's view settings: never rename.
  static let nameID = "name"
  static let sizeID = "size"
  static let modifiedID = "modified"
  static let kindID = "kind"
  static let permissionsID = "permissions"
  static let tagsID = "tags"
  static let createdID = "created"
  static let addedID = "added"
  static let accessedID = "accessed"
  static let ownerID = "owner"
  /// The built-in columns besides Name, in their natural order.
  static let builtins: [Column] = [
    Column(id: sizeID, title: String(localized: "Size"), group: nil, defaultVisible: true),
    Column(
      id: modifiedID, title: String(localized: "Date Modified"), group: nil, defaultVisible: true),
    Column(
      id: createdID, title: String(localized: "Date Created"), group: nil, defaultVisible: false),
    Column(id: addedID, title: String(localized: "Date Added"), group: nil, defaultVisible: false),
    Column(
      id: accessedID, title: String(localized: "Date Accessed"), group: nil, defaultVisible: false),
    Column(id: kindID, title: String(localized: "Kind"), group: nil, defaultVisible: true),
    Column(id: tagsID, title: String(localized: "Tags"), group: nil, defaultVisible: true),
    Column(id: ownerID, title: String(localized: "Owner"), group: nil, defaultVisible: false),
    Column(
      id: permissionsID, title: String(localized: "Permissions"), group: nil, defaultVisible: false),
  ]
  /// Ids remembered at most: plugins come and go, the stored state must not grow forever.
  static let maxStoredColumns = FolderView.maxColumns
  /// Ids longer than this are never stored (they come from plugin manifests).
  static let maxIDLength = FolderView.maxIDLength

  /// The folder's choices: visibility overrides, order, width shares.
  private(set) var state: FolderView.Columns

  init(_ state: FolderView.Columns = FolderView.Columns()) {
    self.state = state.sanitized()
  }

  // MARK: Reading

  func isVisible(_ column: Column) -> Bool {
    column.id == Self.nameID || (state.visibility[column.id] ?? column.defaultVisible)
  }

  /// Every column of `available` except Name, in display order (the header menu).
  func ordered(_ available: [Column]) -> [Column] {
    let candidates = available.filter { $0.id != Self.nameID }
    let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let arranged = state.order.compactMap { byID[$0] }
    let arrangedIDs = Set(arranged.map(\.id))
    return arranged + candidates.filter { !arrangedIDs.contains($0.id) }
  }

  /// The columns the list shows after Name, in order.
  func visibleColumns(among available: [Column]) -> [Column] {
    ordered(available).filter(isVisible)
  }

  /// The column's share of the list's width, if the folder has one for it.
  func share(for id: String) -> Double? {
    state.widths[id]
  }

  // MARK: Changing

  /// Another folder's columns (navigation, or the folder changed in another pane).
  func replace(with columns: FolderView.Columns) {
    let clean = columns.sanitized()
    if clean != state { state = clean }
  }

  func toggle(_ column: Column) {
    guard column.id != Self.nameID, Self.isStorable(column.id) else { return }
    state.visibility[column.id] = !isVisible(column)
    state = state.sanitized()
  }

  /// The list's column ids after the user dragged one (Name is dropped: it is always first).
  func setOrder(_ ids: [String]) {
    let arranged = ids.filter { $0 != Self.nameID && Self.isStorable($0) }
    guard arranged != state.order else { return }
    state.order = arranged
    state = state.sanitized()
  }

  /// Width shares after the user resized a column; columns not listed keep theirs.
  func setShares(_ shares: [String: Double]) {
    var widths = state.widths
    for (id, share) in shares { widths[id] = share }
    let next = FolderView.Columns(visibility: state.visibility, order: state.order, widths: widths)
      .sanitized()
    if next != state { state = next }
  }

  private static func isStorable(_ id: String) -> Bool {
    !id.isEmpty && id.count <= maxIDLength
  }

  // MARK: Shares ↔ points

  /// Points for each column at `available` points of list width: its share,
  /// never below its minimum (the list then scrolls sideways).
  static func widths(shares: [Double], minimums: [Double], available: Double) -> [Double] {
    zip(shares, minimums).map { share, minimum in max(minimum, (share * available).rounded()) }
  }

  /// Shares of `available` for columns now `widths` points wide.
  static func shares(widths: [String: Double], available: Double) -> [String: Double] {
    guard available > 0 else { return [:] }
    return widths.mapValues { $0 / available }
  }
}
