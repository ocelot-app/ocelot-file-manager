import SwiftUI

/// Inline rename editor. Return commits, Escape cancels, losing focus or the
/// item's selection commits, disappearing (scrolled away, view switched) cancels.
struct RenameField: View {
  let original: String
  let isDirectory: Bool
  /// The renamed item is selected. A click elsewhere deselects it: that ends
  /// the rename even when the field never held the keyboard, so no focus
  /// mishap can leave a field open that nothing ends.
  let itemSelected: Bool
  let onCommit: (String) -> Void
  let onCancel: () -> Void

  @State private var text: String
  @State private var finished = false
  @FocusState private var focused: Bool

  init(
    original: String, isDirectory: Bool, itemSelected: Bool,
    onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void
  ) {
    self.original = original
    self.isDirectory = isDirectory
    self.itemSelected = itemSelected
    self.onCommit = onCommit
    self.onCancel = onCancel
    _text = State(initialValue: original)
  }

  var body: some View {
    TextField("Name", text: $text)
      .textFieldStyle(.plain)
      .padding(.horizontal, 2)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 3))
      .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: 1))
      .focused($focused)
      .onSubmit { finish { onCommit(text) } }
      .onExitCommand { finish { onCancel() } }
      .task { await takeKeyboard() }
      .onChange(of: focused) { _, isFocused in
        if !isFocused { finish { onCommit(text) } }
      }
      .onChange(of: itemSelected) { _, selected in
        if !selected { finish { onCommit(text) } }
      }
      // A lazy grid drops off-screen cells: without this the rename would stay
      // open with no field to end it.
      .onDisappear { finish { onCancel() } }
  }

  /// Focus asked for while the field is still being inserted can be dropped
  /// (the grid's own focus is settling in the same update), so it is asked
  /// once more before the name's stem is selected.
  private func takeKeyboard() async {
    focused = true
    try? await Task.sleep(for: Timing.selectStemDelay)
    if !focused {
      focused = true
      try? await Task.sleep(for: Timing.selectStemDelay)
    }
    guard !Task.isCancelled else { return }
    TextSelectionService.selectStem(of: original, isDirectory: isDirectory)
  }

  private func finish(_ action: () -> Void) {
    guard !finished else { return }
    finished = true
    action()
  }
}
