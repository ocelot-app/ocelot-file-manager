import SwiftUI

/// The pane that menu commands act on. Set by PaneView, read by AppCommands.
struct ActivePaneKey: FocusedValueKey {
  typealias Value = PaneModel
}

struct WindowStateKey: FocusedValueKey {
  typealias Value = WindowState
}

extension FocusedValues {
  var activePane: PaneModel? {
    get { self[ActivePaneKey.self] }
    set { self[ActivePaneKey.self] = newValue }
  }

  var windowState: WindowState? {
    get { self[WindowStateKey.self] }
    set { self[WindowStateKey.self] = newValue }
  }
}
