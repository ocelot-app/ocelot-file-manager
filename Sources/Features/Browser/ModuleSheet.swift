import SwiftUI

/// A sheet a module (Pro) shows over a pane: the module builds the content,
/// the core only presents it (`PaneModel.moduleSheet`). Dismissing it — Esc,
/// the module's own Close — clears the slot.
struct ModuleSheet: Identifiable {
  let id = UUID()
  let content: () -> AnyView

  init<Content: View>(@ViewBuilder _ content: @escaping () -> Content) {
    self.content = { AnyView(content()) }
  }
}
