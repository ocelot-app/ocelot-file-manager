import SwiftUI

/// Something a module (Pro) attaches to a pane for a while: it may narrow
/// and badge the listing and show a bar above it, and it hears when the
/// listing changes and when the pane goes away. One at a time per pane.
@MainActor
protocol PaneAttachment: AnyObject {
  /// The listing the views show, from the sorted items.
  func visibleItems(_ sorted: [FileItem], in pane: PaneModel) -> [FileItem]
  /// A badge that wins over search hits and plugin badges.
  func badge(for item: FileItem, in pane: PaneModel) -> (symbol: String, color: String)?
  /// The bar shown above the list.
  func bar(for pane: PaneModel) -> AnyView
  /// The pane's listing was replaced.
  func listingChanged(in pane: PaneModel)
  /// The pane leaves for good (tab closed, panes reduced): end what involves it.
  func paneRetired(_ pane: PaneModel)
}
