import AppKit
import Quartz

/// The system Quick Look panel, shown for one pane at a time. The panel
/// passes the arrow, Home and End keys it receives to its delegate instead
/// of acting on them, so this delegate does the browsing, in the window and
/// in the full-screen slideshow alike: several items are browsed among
/// themselves (the arrows wrap, like the panel's own buttons); a single item
/// asks the pane to move its selection, and the pane then shows the new one.
@MainActor
final class QuickLookPanel: NSObject {
  static let shared = QuickLookPanel()

  enum Move: Equatable { case previous, next, first, last }

  private var items: [URL] = []
  private var owner: ObjectIdentifier?
  /// Moves the owner's selection when the panel shows a single item.
  private var moveSelection: ((Move) -> Void)?
  /// Tells the owner the panel is no longer its: closed by the user, or taken by another pane.
  private var closed: (() -> Void)?

  /// Shows `items` for `owner`, opening the panel when it is not on screen.
  func show(
    _ items: [URL], owner: ObjectIdentifier, moveSelection: @escaping (Move) -> Void,
    closed: @escaping () -> Void
  ) {
    guard !items.isEmpty, let panel = QLPreviewPanel.shared() else { return }
    // Told after the hand-over, so its answer (a dismiss) no longer matches the owner.
    let previousOwnerClosed = self.owner == owner ? nil : self.closed
    self.items = items
    self.owner = owner
    self.moveSelection = moveSelection
    self.closed = closed
    previousOwnerClosed?()
    panel.dataSource = self
    panel.delegate = self
    panel.reloadData()
    panel.currentPreviewItemIndex = 0
    if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
  }

  /// Closes the panel if `owner` still has it; the owner already knows, so it is not told.
  func dismiss(owner: ObjectIdentifier) {
    guard self.owner == owner else { return }
    release()
    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
      panel.isVisible
    else { return }
    panel.close()
  }

  /// Where `move` goes from `index` among `count` items; the arrows wrap around.
  static func index(_ move: Move, from index: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    switch move {
    case .previous: return (index + count - 1) % count
    case .next: return (index + 1) % count
    case .first: return 0
    case .last: return count - 1
    }
  }

  private func release() {
    items = []
    owner = nil
    moveSelection = nil
    closed = nil
  }

  /// Plain arrows, Home and End browse; Space closes, as it opened; anything else is the panel's.
  private func handle(_ event: NSEvent, in panel: QLPreviewPanel) -> Bool {
    guard event.type == .keyDown,
      event.modifierFlags.intersection([.command, .option, .control]).isEmpty
    else { return false }
    if event.charactersIgnoringModifiers == " " {
      panel.close()
      return true
    }
    let move: Move
    switch event.specialKey {
    case .leftArrow?, .upArrow?: move = .previous
    case .rightArrow?, .downArrow?: move = .next
    case .home?: move = .first
    case .end?: move = .last
    default: return false
    }
    guard items.count > 1 else {
      moveSelection?(move)
      return true
    }
    panel.currentPreviewItemIndex = Self.index(
      move, from: panel.currentPreviewItemIndex, count: items.count)
    return true
  }
}

extension QuickLookPanel: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
    MainActor.assumeIsolated { items.count }
  }

  nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int)
    -> (any QLPreviewItem)!
  {
    MainActor.assumeIsolated { items.indices.contains(index) ? items[index] as NSURL : nil }
  }

  nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    MainActor.assumeIsolated {
      guard let panel, let event else { return false }
      return handle(event, in: panel)
    }
  }

  nonisolated func windowWillClose(_ notification: Notification) {
    MainActor.assumeIsolated {
      let closed = self.closed
      release()
      closed?()
    }
  }
}
