import AppKit
import SwiftUI

/// Icon button that lifts and gets a soft background while hovered. Hover is
/// tracked with `.onHover` (a tracking area, no gesture recognizer), so it is
/// safe anywhere, including near tables, whose rows lose clicks to recognizers.
struct HoverIconButtonStyle: ButtonStyle {
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(4)
      .background(
        RoundedRectangle(cornerRadius: 5)
          .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : (hovering ? 0.10 : 0)))
      )
      .scaleEffect(configuration.isPressed ? 0.94 : (hovering ? 1.12 : 1))
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .animation(.easeOut(duration: 0.15), value: hovering)
      .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
  }
}

/// A path segment's background: soft under the pointer, stronger while pressed,
/// the accent colour while a drag is over it.
struct BreadcrumbSegmentHighlight: ViewModifier {
  var dropTargeted = false
  var pressed = false
  @State private var hovering = false

  /// As tall as a hovered icon button beside it (HoverIconButtonStyle).
  private static let height: CGFloat = 26

  private var fill: Color {
    if dropTargeted { return Color.accentColor.opacity(0.25) }
    return Color.primary.opacity(pressed ? 0.18 : (hovering ? 0.10 : 0))
  }

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, 4)
      .frame(height: Self.height)
      .background(fill, in: RoundedRectangle(cornerRadius: 5))
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .animation(.easeOut(duration: 0.15), value: hovering)
  }
}

/// A path segment as a button: the whole highlighted area takes the click.
struct BreadcrumbSegmentStyle: ButtonStyle {
  let dropTargeted: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.modifier(
      BreadcrumbSegmentHighlight(dropTargeted: dropTargeted, pressed: configuration.isPressed))
  }
}

/// Invisible overlay that watches for a mouse-down outside its own bounds
/// (in the same window) and calls `onClickOutside`. Used to leave the path
/// editor: the file table never takes key focus from the text field, so
/// focus-based dismissal does not fire. The event is passed through unchanged,
/// so the click still selects a row or presses a button.
struct ClickOutsideCanceller: View {
  let onClickOutside: () -> Void

  var body: some View {
    LocalEventMonitor(mask: [.leftMouseDown, .rightMouseDown]) { event, view in
      let point = view.convert(event.locationInWindow, from: nil)
      if !view.bounds.contains(point) { DispatchQueue.main.async { onClickOutside() } }
      return event
    }
  }
}
