import Foundation

/// One entry of the selection context menu: a registry command or one of
/// the two hand-built submenus.
enum SelectionMenuEntry: Hashable {
  case command(CommandID)
  case openWith
  case tags
}

/// What the selection context menu shows for `selection` in `pane`, as
/// sections of entries in order. `SelectionContextMenu` renders exactly
/// this, so the menu's contents are testable without a window. Everything
/// is decided from `selection`, the menu's subject, never from the pane's
/// selection: in the icon view, the gallery and search results a right-click
/// on another item leaves the selection as it was.
@MainActor
enum SelectionMenuLayout {
  /// The open commands, in menu order; Open With ▸ follows the last one shown.
  static let openCommands: [CommandID] = [.openInNewTab, .open]

  /// The modifier keys held as the menu opens: each swaps one command for
  /// its variant in place, as the system's menus do with ⌥.
  struct Alternates {
    /// ⇧: Move to Trash becomes Delete Permanently.
    var deletesPermanently = false
    /// ⌥: Open in New Tab becomes Open in New Window.
    var opensInNewWindow = false

    func replacing(_ id: CommandID) -> CommandID {
      if id == .moveToTrash, deletesPermanently { return .deletePermanently }
      if id == .openInNewTab, opensInNewWindow { return .openInNewWindow }
      return id
    }
  }

  static func sections(
    registry: CommandRegistry, pane: PaneModel, selection: [FileItem],
    alternates: Alternates = Alternates()
  ) -> [[SelectionMenuEntry]] {
    CommandSection.allCases.compactMap { section in
      let entries = entries(
        in: section, registry: registry, pane: pane, selection: selection,
        alternates: alternates)
      return entries.isEmpty ? nil : entries
    }
  }

  private static func entries(
    in section: CommandSection, registry: CommandRegistry, pane: PaneModel,
    selection: [FileItem], alternates: Alternates
  ) -> [SelectionMenuEntry] {
    let ids = registry.contextCommands(in: section, pane: pane, selection: selection).map(\.id)
    let lastOpen = ids.last(where: openCommands.contains)
    var entries: [SelectionMenuEntry] = []
    for id in ids {
      entries.append(.command(alternates.replacing(id)))
      guard id == lastOpen else { continue }
      if OpenWithMenu.applies(to: selection) { entries.append(.openWith) }
      if registry.isApplicable(.ejectVolume, pane: pane, selection: selection) {
        entries.append(.command(.ejectVolume))
      }
    }
    if section == .info, TagsMenu.applies(to: selection, in: pane) { entries.append(.tags) }
    return entries
  }
}
