import Foundation

extension CommandID {
  static let changeIcon = CommandID("ocelot.file.changeIcon")
  static let removeCustomIcon = CommandID("ocelot.file.removeCustomIcon")
}

extension CommandRegistry {
  /// Properties ▸ icon buttons: one real folder on disk (not a link, not inside an archive).
  func registerIconCommands() {
    let applies: SelectionPredicate = { pane, items in
      guard let item = items.first else { return false }
      return pane.canChangeIcon(of: item)
    }
    // A change running in the pane or a name being edited only dims the
    // buttons (`ready`); Properties keeps showing them.
    register(
      Self.menuBar(.changeIcon, "Change Icon…", Rule.exactlyOne), applicable: applies,
      enabled: Self.ready
    ) { _, pane in
      guard let item = pane.selectedItems.first else { return }
      pane.chooseIcon(for: item)
    }
    register(
      Self.menuBar(.removeCustomIcon, "Remove Custom Icon", Rule.exactlyOne),
      applicable: applies, enabled: Self.ready
    ) { _, pane in
      guard let item = pane.selectedItems.first else { return }
      pane.removeCustomIcon(of: item)
    }
  }
}
