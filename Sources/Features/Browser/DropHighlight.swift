import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Ends the highlight of a drop target with the drag. SwiftUI asks a target
/// once more after the drop is done, and that call lights it up again; no
/// call follows it, and none comes to a target whose drag ends without the
/// pointer leaving it. So the mouse button decides: no drag outlives it.
private struct DropHighlight: ViewModifier {
  /// Short enough to pass for "at once".
  private static let check: Duration = .milliseconds(50)

  @Binding var targeted: Bool

  func body(content: Content) -> some View {
    content.task(id: targeted) {
      guard targeted else { return }
      while DragDrop.isButtonDown() {
        try? await Task.sleep(for: Self.check)
        if Task.isCancelled { return }
      }
      targeted = false
    }
  }
}

extension DragDrop {
  /// Whether a mouse button is held anywhere; a test puts its own answer here.
  @MainActor static var isButtonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
}

extension View {
  /// `onDrop` for a delegate that sets `targeted` itself.
  func onDrop(
    of types: [UTType], delegate: some DropDelegate, highlight targeted: Binding<Bool>
  ) -> some View {
    onDrop(of: types, delegate: delegate).modifier(DropHighlight(targeted: targeted))
  }
}
