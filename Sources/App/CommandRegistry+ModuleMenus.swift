import Foundation

/// A menu a module (Pro) may add its commands to. Context menus of a
/// selection need none of this: commands with `.contextMenu` placement show
/// there by their section.
enum ModuleMenu: Hashable {
  /// File, after Properties.
  case file
  /// View, between the folder-view items and Find.
  case view
  /// A menu of its own, shown only when a module lists something in it.
  case tools
  /// The context menu of an empty area in a pane.
  case background
}

/// One listed command; `group` keeps runs together, `submenu` names the submenu its group opens.
struct ModuleMenuEntry: Equatable {
  let id: CommandID
  let group: String
  let submenu: String?
}

/// A module command offered as a toolbar button, with its SF Symbol. A
/// command with a checkmark shows `checkedSymbol` while it is on, so a
/// toggle on the toolbar says its state as its menu item does.
struct ToolbarOffer: Equatable, Identifiable {
  let id: CommandID
  let symbol: String
  var checkedSymbol: String? = nil
}

/// Commands that pick one of several modes (the tab's layout), offered as
/// one segmented toolbar control: a group of buttons would split into
/// separate items in Icon and Text. Each choice is a command with a
/// checkmark; the checked one is the selected segment.
struct ToolbarChoiceOffer: Equatable, Identifiable {
  /// The toolbar item id; kept stable, or the user's placement is lost.
  let id: String
  let title: LocalizedStringResource
  let choices: [ToolbarOffer]
}

/// A run of entries of one group, in listing order: menus put a divider between runs.
struct ModuleMenuSection: Equatable {
  let submenu: String?
  var ids: [CommandID]
}

extension CommandRegistry {
  /// The menu's entries in runs of one group each.
  func moduleSections(_ menu: ModuleMenu) -> [ModuleMenuSection] {
    var sections: [ModuleMenuSection] = []
    var lastGroup: String?
    for entry in moduleMenuEntries[menu, default: []] {
      if entry.group == lastGroup, !sections.isEmpty {
        sections[sections.count - 1].ids.append(entry.id)
      } else {
        sections.append(ModuleMenuSection(submenu: entry.submenu, ids: [entry.id]))
      }
      lastGroup = entry.group
    }
    return sections
  }

  /// The runs a context menu shows: commands that do not apply here are left
  /// out, and a run left empty with them.
  func moduleSections(
    _ menu: ModuleMenu, applicableTo pane: PaneModel?, selection: [FileItem]?
  ) -> [ModuleMenuSection] {
    moduleSections(menu).compactMap { section in
      var shown = section
      shown.ids = section.ids.filter { isApplicable($0, pane: pane, selection: selection) }
      return shown.ids.isEmpty ? nil : shown
    }
  }

  /// Nil for a plain command; without a pane a checkmark command is off.
  func isChecked(_ id: CommandID, pane: PaneModel?) -> Bool? {
    guard let isOn = checkmarks[id] else { return nil }
    return pane.map(isOn) ?? false
  }
}
