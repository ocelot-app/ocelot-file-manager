import SwiftUI

/// The panes area of a tab: one pane, or — when a module arranges them — the
/// tab's panes together.
struct PanesContainerView: View {
  @Bindable var tab: TabState
  @Environment(ProExtensions.self) private var proExtensions

  var body: some View {
    if tab.panes.count > 1, let arrangement = proExtensions.paneArrangement {
      arrangement.content(for: tab)
    } else {
      TabPaneView(pane: tab.activePane)
    }
  }
}

/// One pane with its own breadcrumb, as a tab shows it.
struct TabPaneView: View {
  let pane: PaneModel

  /// Below this a pane's columns and breadcrumb stop being usable.
  static let minWidth: CGFloat = 220
  static let minHeight: CGFloat = 160

  var body: some View {
    VStack(spacing: 0) {
      BreadcrumbView(pane: pane)
      Divider()
      PaneView(model: pane)
    }
    .id(pane.id)
    .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
