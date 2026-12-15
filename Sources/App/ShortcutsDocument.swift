import Foundation

/// The user guide's page of keyboard shortcuts. `make docs` writes it from the
/// table the menu bar binds (`BuiltinShortcut.table`) and the registry's
/// titles, so the page and the menus cannot disagree; a test compares the
/// checked-in page with this text.
enum ShortcutsDocument {
  struct Section {
    let title: String
    let ids: [CommandID]
  }

  /// The menu commands by topic, in the page's order. Every id in
  /// `BuiltinShortcut.table` is listed exactly once (the test checks).
  static let sections: [Section] = [
    Section(
      title: "Go",
      ids: [.goBack, .goForward, .goUp, .editPath, .connectToServer, .ejectVolume, .reload]),
    Section(
      title: "Files",
      ids: [
        .open, .rename, .newFolder, .makeAlias, .duplicate, .getInfo, .moveToTrash,
        .deletePermanently,
      ]),
    Section(title: "Edit", ids: [.cut, .copy, .paste, .selectAll, .undo, .redo]),
    Section(
      title: "View",
      ids: [
        .viewGridSmall, .viewGridMedium, .viewGridLarge, .viewList, .viewGallery, .zoomIn,
        .zoomOut, .zoomReset, .toggleHidden, .toggleSidebar,
      ]),
    Section(title: "Search", ids: [.find]),
    Section(
      title: "Tabs and windows",
      ids: [.newTab, .closeTab, .previousTab, .nextTab, .closeWindow]),
  ]

  /// Keys the file list answers to without a menu item of their own.
  static let listKeys: [(action: String, keys: String)] = [
    ("Open the selection", "Return, ⌘↓"),
    ("Quick Look", "Space"),
    ("Rename", "F2, or a second click on the name of a selected item; several items: Batch Rename"),
    ("Move to Trash", "⌫ (with nothing selected, ⌫ goes Back)"),
    ("Delete Permanently", "⇧⌫"),
    ("Back / Forward", "⌘← / ⌘→"),
    ("Redo", "⌘Y"),
    ("First / last item", "Home / End"),
    ("Extend the selection", "⇧ with the arrow keys"),
    ("Clear the selection", "Esc"),
  ]

  @MainActor
  static func markdown(registry: CommandRegistry) -> String {
    var lines = [
      "# Keyboard shortcuts",
      "",
      "`make docs` writes this page from the table the menus use. To change it,",
      "change the table (`Sources/App/BuiltinShortcuts.swift`) or the generator",
      "(`Sources/App/ShortcutsDocument.swift`) and run `make docs` again.",
      "",
    ]
    for section in sections {
      lines += ["## \(section.title)", "", "| Command | Keys |", "|---|---|"]
      for id in section.ids {
        let keys = BuiltinShortcut.of(id)?.display ?? "—"
        lines.append("| \(registry.title(for: id)) | \(keys) |")
      }
      lines.append("")
    }
    lines += ["## In the file list", "", "| Action | Keys |", "|---|---|"]
    for entry in listKeys {
      lines.append("| \(entry.action) | \(entry.keys) |")
    }
    lines += [
      "",
      "⌘H hides the app and ⌥⌘H hides the other apps, as in every Mac app.",
      "Plugins cannot bind shortcuts. The Pro edition adds ⇧⌘S (Show Shelf) and",
      "⇧⌘D (Find Duplicates…).",
    ]
    return lines.joined(separator: "\n") + "\n"
  }
}
