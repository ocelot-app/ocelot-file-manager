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
  static let openCommands: [CommandID] = [.open, .openInNewWindow, .openInNewTab]

  static func sections(
    registry: CommandRegistry, pane: PaneModel, selection: [FileItem],
    deletesPermanently: Bool = false
  ) -> [[SelectionMenuEntry]] {
    CommandSection.allCases.compactMap { section in
      let entries = entries(
        in: section, registry: registry, pane: pane, selection: selection,
        deletesPermanently: deletesPermanently)
      return entries.isEmpty ? nil : entries
    }
  }

  private static func entries(
    in section: CommandSection, registry: CommandRegistry, pane: PaneModel,
    selection: [FileItem], deletesPermanently: Bool
  ) -> [SelectionMenuEntry] {
    let ids = registry.contextCommands(in: section, pane: pane, selection: selection).map(\.id)
    let lastOpen = ids.last(where: openCommands.contains)
    var entries: [SelectionMenuEntry] = []
    for id in ids {
      // Shift turns Delete into Delete Permanently in place.
      entries.append(.command(id == .moveToTrash && deletesPermanently ? .deletePermanently : id))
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
