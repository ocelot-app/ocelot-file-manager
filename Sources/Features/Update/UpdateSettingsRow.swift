import SwiftUI

/// Settings ▸ General: the switch for the daily update check, with what the
/// check sends.
struct UpdateSettingsRow: View {
  @Environment(UpdateModel.self) private var updates: UpdateModel?
  /// A caption sits close under its control, as in the rest of Settings.
  private static let captionSpacing: CGFloat = 4

  var body: some View {
    if let updates {
      Section {
        VStack(alignment: .leading, spacing: Self.captionSpacing) {
          Toggle(
            "Check for updates automatically",
            isOn: Binding(
              get: { updates.checksAutomatically }, set: { updates.setChecksAutomatically($0) }))
          Text(
            "Once a day Ocelot asks getocelot.app for the newest version. The request carries the versions of Ocelot and macOS, and nothing about you."
          )
          .font(.caption).foregroundStyle(.secondary)
          if let error = updates.saveError {
            Text(error).font(.caption).foregroundStyle(.red)
          }
        }
        LabeledContent("Version \(updates.currentVersion)") {
          Button("Check Now") { updates.checkNow() }
        }
      } header: {
        Text("Updates")
      }
      .task { await updates.load() }
    }
  }
}
