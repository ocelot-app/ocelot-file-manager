import Foundation

extension CommandID {
  static let openWithOther = CommandID("ocelot.file.openWithOther")
}

extension CommandRegistry {
  /// Open With ▸ Other…: any app, once, for the selected files.
  func registerOpenWith() {
    register(
      Self.menuBar(.openWithOther, "Other…", Rule.atLeastOne),
      enabled: { pane in
        !pane.isEditingField && pane.selectedItems.contains { pane.canChooseApp(for: $0) }
      },
      execute: { _, pane in
        pane.openWithOther(pane.selectedItems.filter { pane.canChooseApp(for: $0) })
      })
  }
}
