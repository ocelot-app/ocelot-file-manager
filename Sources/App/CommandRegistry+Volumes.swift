import Foundation

extension CommandID {
  static let ejectVolume = CommandID("ocelot.file.ejectVolume")
}

extension CommandRegistry {
  /// File ▸ Eject (⌘E): the selected volume, never the startup disk.
  func registerVolumeCommands() {
    register(
      Self.menuBar(.ejectVolume, "Eject", AvailabilityRule(minSelection: 1, maxSelection: 1)),
      applicable: { pane, items in pane.ejectableVolume(for: items) != nil },
      enabled: { !$0.isEditingField },
      title: { pane, items in
        pane.ejectableVolume(for: items).map(PaneModel.ejectTitle) ?? String(localized: "Eject")
      },
      execute: { _, pane in
        guard let volume = pane.ejectableVolume(for: pane.selectedItems) else { return }
        pane.eject(volume)
      })
  }
}
