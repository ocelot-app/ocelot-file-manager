import SwiftUI

/// Keeps the shared Quick Look panel in step with a pane's `quickLookItems`.
struct QuickLookHost: ViewModifier {
  let model: PaneModel

  private var owner: ObjectIdentifier { ObjectIdentifier(model) }

  func body(content: Content) -> some View {
    content
      .onChange(of: model.quickLookItems) { _, items in show(items) }
      .onDisappear {
        QuickLookPanel.shared.dismiss(owner: owner)
        model.closeQuickLook()
      }
  }

  private func show(_ items: [URL]?) {
    guard let items else {
      QuickLookPanel.shared.dismiss(owner: owner)
      return
    }
    QuickLookPanel.shared.show(
      items, owner: owner,
      moveSelection: { [weak model] move in model.map { Self.apply(move, to: $0) } },
      closed: { [weak model] in model?.closeQuickLook() })
  }

  /// One item on show: the panel's keys move the pane's selection through the listing.
  private static func apply(_ move: QuickLookPanel.Move, to model: PaneModel) {
    switch move {
    case .previous: model.moveSelection(by: -1)
    case .next: model.moveSelection(by: 1)
    case .first: model.selectFirst()
    case .last: model.selectLast()
    }
  }
}
