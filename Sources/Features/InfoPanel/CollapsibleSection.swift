import SwiftUI

/// A Properties section that opens and closes from anywhere on its header
/// row — chevron, title or the space between. Starts as `initiallyExpanded`
/// (collapsed unless said otherwise); the choice is remembered under `storageKey`.
struct CollapsibleSection<Content: View>: View {
  private let title: LocalizedStringResource
  @AppStorage private var expanded: Bool
  @Environment(\.layoutDirection) private var layoutDirection
  private let content: () -> Content

  init(
    _ title: LocalizedStringResource, storageKey: String, initiallyExpanded: Bool = false,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.title = title
    _expanded = AppStorage(wrappedValue: initiallyExpanded, storageKey)
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Not a DisclosureGroup: on macOS its chevron and label are separate
      // targets and the gap between them ignores clicks.
      Button {
        withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          // "forward" points left in a right-to-left layout; turning it
          // down then takes the opposite rotation.
          Image(systemName: "chevron.forward")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? (layoutDirection == .rightToLeft ? -90 : 90) : 0))
            .frame(width: 12)
          Text(title).font(.subheadline.bold())
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
      if expanded {
        content()
      }
    }
  }
}
