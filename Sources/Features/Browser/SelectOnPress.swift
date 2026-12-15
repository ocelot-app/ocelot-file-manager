import SwiftUI

extension View {
  /// Runs `press` once when the left button goes down on this view (grid and
  /// filmstrip cells select on press, see PaneModel.cellPressed).
  func onLeftMousePress(_ press: @escaping () -> Void) -> some View {
    modifier(LeftMousePress(press: press))
  }
}

/// A simultaneous zero-distance drag reports the press; the tap that ends a
/// click and drag-and-drop still run. `pressing` is gesture state, reset by
/// SwiftUI when the gesture ends or is cancelled (a drag-and-drop took over),
/// so the moves after the press never repeat it and no press is missed.
private struct LeftMousePress: ViewModifier {
  let press: () -> Void
  @GestureState private var pressing = false

  func body(content: Content) -> some View {
    content.simultaneousGesture(
      DragGesture(minimumDistance: 0).updating($pressing) { _, pressing, _ in
        guard !pressing else { return }
        pressing = true
        press()
      })
  }
}
