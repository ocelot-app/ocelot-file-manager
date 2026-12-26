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

  /// What a folder the system needs (`EssentialFolders`) always refuses.
  private static let refusedForProtected: Set<CommandID> = [.cut, .rename, .moveToTrash]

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

  /// The same menu for a row of the sidebar tree, decided from the row alone.
  static func sections(
    registry: CommandRegistry, pane: PaneModel, tree subject: TreeSubject,
    alternates: Alternates = Alternates()
  ) -> [[SelectionMenuEntry]] {
    let opensWith = subject.isOnDisk && OpenWithMenu.applies(to: [subject.item])
    return CommandSection.allCases.compactMap { section in
      let ids = registry.contextCommands(in: section).map(\.id)
        .filter { registry.isApplicable($0, tree: subject, pane: pane) }
      let entries = entries(
        in: section, ids: ids, afterOpen: opensWith ? [.openWith] : [],
        tags: subject.takesTags, alternates: alternates)
      return entries.isEmpty ? nil : entries
    }
  }

  private static func entries(
    in section: CommandSection, registry: CommandRegistry, pane: PaneModel,
    selection: [FileItem], alternates: Alternates
  ) -> [SelectionMenuEntry] {
    // Offering what is always refused helps nobody; the keys still answer
    // with the reason.
    let listed = selection.map { (url: $0.url, isLink: $0.isSymlink) }
    let isProtected = EssentialFolders.listedRefusal(of: listed) != nil
    var afterOpen: [SelectionMenuEntry] = []
    if OpenWithMenu.applies(to: selection) { afterOpen.append(.openWith) }
    if registry.isApplicable(.ejectVolume, pane: pane, selection: selection) {
      afterOpen.append(.command(.ejectVolume))
    }
    return entries(
      in: section,
      ids: registry.contextCommands(in: section, pane: pane, selection: selection).map(\.id)
        .filter { !isProtected || !refusedForProtected.contains($0) },
      afterOpen: afterOpen, tags: TagsMenu.applies(to: selection, in: pane),
      alternates: alternates)
  }

  /// One order for both menus: `afterOpen` follows the last open command,
  /// Tags ends the information section.
  private static func entries(
    in section: CommandSection, ids: [CommandID], afterOpen: [SelectionMenuEntry], tags: Bool,
    alternates: Alternates
  ) -> [SelectionMenuEntry] {
    let lastOpen = ids.last(where: openCommands.contains)
    var entries: [SelectionMenuEntry] = []
    for id in ids {
      entries.append(.command(alternates.replacing(id)))
      if id == lastOpen { entries += afterOpen }
    }
    if section == .info, tags { entries.append(.tags) }
    return entries
  }
}
