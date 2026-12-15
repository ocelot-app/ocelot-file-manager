import SwiftUI

/// A drawing of the Full Disk Access pane built from the app's own controls:
/// a window, a list with two blank rows and Ocelot's row, its switch pointed
/// out. No picture of System Settings and none of Apple's icons (those need
/// Apple's licence); the drawing follows the app's language and appearance.
struct AccessPaneSketch: View {
  let granted: Bool

  private static let cornerRadius: CGFloat = 10
  private static let rowIcon: CGFloat = 22

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      titleBar
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        Text("Full Disk Access").font(.headline)
        VStack(spacing: 0) {
          placeholderRow(width: 110)
          Divider()
          ocelotRow
          Divider()
          placeholderRow(width: 80)
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        HStack(spacing: 2) {
          Image(systemName: "plus")
          Image(systemName: "minus")
        }
        .font(.caption).foregroundStyle(.secondary)
      }
      .padding(12)
    }
    .background(RoundedRectangle(cornerRadius: Self.cornerRadius).fill(.quaternary.opacity(0.5)))
    .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius).strokeBorder(.separator))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Full Disk Access list with Ocelot File Manager switched on"))
  }

  private var titleBar: some View {
    HStack(spacing: 6) {
      ForEach(0..<3, id: \.self) { _ in
        Circle().fill(.tertiary).frame(width: 10, height: 10)
      }
      Spacer()
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
  }

  /// Ocelot's row: its real icon and name, the switch ringed in the accent
  /// colour until the access is granted.
  private var ocelotRow: some View {
    HStack(spacing: 8) {
      Image(nsImage: IconProvider.icon(for: Bundle.main.bundleURL))
        .resizable()
        .frame(width: Self.rowIcon, height: Self.rowIcon)
      Text(verbatim: "Ocelot File Manager")
      Spacer()
      Toggle("", isOn: .constant(true))
        .toggleStyle(.switch)
        .labelsHidden()
        .controlSize(.small)
        .allowsHitTesting(false)
        .padding(3)
        .overlay(
          Capsule().strokeBorder(Color.accentColor, lineWidth: 2).opacity(granted ? 0 : 1))
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }

  /// Another app's row, left blank: the user's own list differs anyway.
  private func placeholderRow(width: CGFloat) -> some View {
    HStack(spacing: 8) {
      RoundedRectangle(cornerRadius: 5).fill(.quaternary)
        .frame(width: Self.rowIcon, height: Self.rowIcon)
      RoundedRectangle(cornerRadius: 3).fill(.quaternary).frame(width: width, height: 8)
      Spacer()
      Toggle("", isOn: .constant(false))
        .toggleStyle(.switch)
        .labelsHidden()
        .controlSize(.small)
        .allowsHitTesting(false)
        .padding(3)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .opacity(0.6)
  }
}
