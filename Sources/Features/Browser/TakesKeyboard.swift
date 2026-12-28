import SwiftUI

/// Gives a file view the keyboard when it appears, so the arrows, F2 and
/// Delete work right after a change of the view mode. The list, an AppKit
/// view, does the same in `FileTableView.Coordinator.takeKeyboard`.
struct TakesKeyboard: ViewModifier {
  let model: PaneModel
  let focused: FocusState<Bool>.Binding

  func body(content: Content) -> some View {
    content
      .focused(focused)
      .task { await take() }
  }

  /// Asked twice: focus taken while the old view is still in the window goes
  /// away with that view.
  private func take() async {
    guard model.givesKeyboardToNewView else { return }
    focused.wrappedValue = true
    try? await Task.sleep(for: Timing.keyboardSettleDelay)
    guard !Task.isCancelled, !focused.wrappedValue, model.givesKeyboardToNewView else { return }
    focused.wrappedValue = true
  }
}
