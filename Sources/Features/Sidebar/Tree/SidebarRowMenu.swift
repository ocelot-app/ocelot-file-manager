import SwiftUI

/// The context menu of a sidebar row: the pane's menu for the same item
/// (`SelectionMenuLayout`), then what only the sidebar has.
struct SidebarRowMenu: View {
  let pane: PaneModel
  let sidebar: SidebarModel
  let subject: TreeSubject
  /// Optional: a list hosted without the app's environment still draws its rows.
  @Environment(CommandRegistry.self) private var registry: CommandRegistry?

  var body: some View {
    if let registry {
      let sections = SelectionMenuLayout.sections(
        registry: registry, pane: pane, tree: subject,
        alternates: .init(
          deletesPermanently: InputState.isShiftDown, opensInNewWindow: InputState.isOptionDown))
      ForEach(Array(sections.enumerated()), id: \.offset) { _, entries in
        Section {
          ForEach(entries, id: \.self) { entry in row(entry, registry) }
        }
      }
    }
    if subject.role != .list, subject.role != .trash { sidebarItems }
  }

  @ViewBuilder
  private func row(_ entry: SelectionMenuEntry, _ registry: CommandRegistry) -> some View {
    switch entry {
    case .command(let id):
      Button(registry.title(for: id, tree: subject, pane: pane)) {
        registry.perform(id, tree: subject, pane: pane)
      }
      .disabled(!registry.isEnabled(id, tree: subject, pane: pane))
    case .openWith:
      OpenWithMenu(
        model: pane, selection: [subject.item],
        openWithOther: { pane.openWithOther([subject.item]) })
    case .tags:
      TagsMenu(
        model: pane, selection: [subject.item],
        toggle: { pane.toggleTag($0, onTreeItem: subject) })
    }
  }

  @ViewBuilder private var sidebarItems: some View {
    Section {
      if sidebar.isFavorite(subject.item.url) {
        Button("Remove from Favorites") {
          sidebar.removeFavorite(subject.item.url.standardizedFileURL.path)
        }
      }
      Button("Copy Path") {
        PasteboardService.shared.copyString(
          LocationText.address(of: subject.entry) ?? subject.entry.path)
      }
    }
    if let screen = sidebar.screenSharingName(forShareAt: subject.entry) {
      Section {
        Button("Share Screen…") { sidebar.shareScreen(of: screen, pane: pane) }
      }
    }
    if let volume = sidebar.ejectableVolume(at: subject.entry) {
      Section {
        Button(PaneModel.ejectTitle(for: volume)) { pane.eject(volume) }
      }
    }
  }
}

/// Gives a sidebar row its menu, and reads what the menu needs to know when
/// the pointer arrives. `.onHover` is a tracking area, not a recognizer:
/// gestures around list rows swallow clicks.
struct SidebarRowCommands: ViewModifier {
  let pane: PaneModel
  let sidebar: SidebarModel
  let subject: TreeSubject
  /// The row's contents were listed, so macOS and the server have answered already.
  var wasListed = false

  func body(content: Content) -> some View {
    content
      .contextMenu { SidebarRowMenu(pane: pane, sidebar: sidebar, subject: subject) }
      .onHover { inside in
        if inside { sidebar.pointerEntered(subject, wasListed: wasListed) }
      }
  }
}
