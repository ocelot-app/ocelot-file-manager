import AppKit
import SwiftUI

/// SwiftUI's `List` lets its rows be moved and nothing else, so a drag onto
/// another disk, or with ⌥ held, would promise a move. No modifier changes it;
/// the table under the list takes it like any other.
@MainActor
final class GroupedRowDrag {
  /// What the rows' drags allow: a move only, until the table has been told.
  private(set) var operations: NSDragOperation = .move

  fileprivate func allowEverything(on table: NSTableView) {
    table.setDraggingSourceOperationMask(DragDrop.ownOperations, forLocal: true)
    operations = DragDrop.ownOperations
  }
}

/// Goes behind something inside the list (a section's header): the table is
/// then that of its own scroll view, never another list of the window.
struct GroupedRowDragSetup: NSViewRepresentable {
  let drag: GroupedRowDrag

  func makeNSView(context: Context) -> NSView { TableFinder(drag: drag) }
  func updateNSView(_ view: NSView, context: Context) {}

  private final class TableFinder: NSView {
    private let drag: GroupedRowDrag

    init(drag: GroupedRowDrag) {
      self.drag = drag
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // A header pinned to the top floats in the scroll view, beside the
      // table; `enclosingScrollView` is nil there.
      var ancestor = superview
      while let view = ancestor, !(view is NSScrollView) { ancestor = view.superview }
      guard let table = (ancestor as? NSScrollView)?.documentView as? NSTableView else { return }
      drag.allowEverything(on: table)
    }
  }
}
