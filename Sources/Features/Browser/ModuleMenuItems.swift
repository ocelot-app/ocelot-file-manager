import SwiftUI

/// The commands a module (Pro) listed for one menu: runs of a group divided,
/// a group with a submenu title as that submenu, checkmark commands as
/// toggles. Without a module it shows nothing.
struct ModuleMenuItems: View {
  let menu: ModuleMenu
  let registry: CommandRegistry
  let pane: PaneModel?
  /// The empty-area menu asks with an empty selection.
  var selection: [FileItem]?
  /// A context menu leaves out what does not apply here; the menu bar dims it.
  var hidesInapplicable = false
  /// Runs before the command (the empty-area menu clears the selection first).
  var prepare: () -> Void = {}

  private var sections: [ModuleMenuSection] {
    hidesInapplicable
      ? registry.moduleSections(menu, applicableTo: pane, selection: selection)
      : registry.moduleSections(menu)
  }

  var body: some View {
    ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
      if index > 0 { Divider() }
      if let submenu = section.submenu {
        Menu(submenu) { items(section.ids) }
      } else {
        items(section.ids)
      }
    }
  }

  private func items(_ ids: [CommandID]) -> some View {
    ForEach(ids, id: \.self) { id in
      withShortcut(control(id), id)
    }
  }

  @ViewBuilder
  private func control(_ id: CommandID) -> some View {
    let title = registry.title(for: id, pane: pane)
    let enabled = registry.isEnabled(id, pane: pane, selection: selection)
    if let checked = registry.isChecked(id, pane: pane) {
      Toggle(isOn: Binding(get: { checked }, set: { _ in run(id) })) { Text(title) }
        .disabled(!enabled)
    } else {
      Button(title) { run(id) }
        .disabled(!enabled)
    }
  }

  @ViewBuilder
  private func withShortcut(_ control: some View, _ id: CommandID) -> some View {
    if let shortcut = registry.shortcut(for: id) {
      control.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    } else {
      control
    }
  }

  private func run(_ id: CommandID) {
    prepare()
    registry.perform(id, pane: pane)
  }
}
