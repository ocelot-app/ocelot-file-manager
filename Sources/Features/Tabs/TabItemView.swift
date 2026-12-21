import AppKit
import SwiftUI

/// One tab, drawn like a real tab: rounded top corners, flat bottom; the
/// active one shares the content's background and sits on top of the strip's
/// bottom hairline, inactive ones are flat with a separator between them.
struct TabItemView: View {
  let tab: TabState
  let isActive: Bool
  let canClose: Bool
  let activate: () -> Void
  let close: () -> Void
  @State private var hovering = false

  private var shape: UnevenRoundedRectangle {
    UnevenRoundedRectangle(
      topLeadingRadius: 7, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 7)
  }

  private var fill: Color {
    if isActive { return Color(nsColor: .controlBackgroundColor) }
    return hovering ? Color.primary.opacity(0.07) : .clear
  }

  var body: some View {
    HStack(spacing: 6) {
      Image(nsImage: IconProvider.icon(for: tab.url, isFolder: true))
        .resizable()
        .frame(width: 15, height: 15)
      Text(NameDirection.plain(tab.title))
        .font(.callout)
        .fontWeight(isActive ? .medium : .regular)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: close) {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .bold))
          .frame(width: 16, height: 16)
      }
      .buttonStyle(TabCloseButtonStyle())
      .opacity(canClose && (hovering || isActive) ? 1 : 0)
      .help("Close Tab (⌘W)")
    }
    .padding(.leading, 10)
    .padding(.trailing, 6)
    .frame(minWidth: TabBarView.tabMinWidth, maxWidth: TabBarView.tabMaxWidth)
    .frame(height: TabBarView.stripHeight - 4)
    .padding(.top, 4)  // tabs grow from the bottom edge
    .background {
      shape.fill(fill)
        .overlay(shape.strokeBorder(Color.primary.opacity(isActive ? 0.14 : 0), lineWidth: 1))
        .padding(.top, 3)
        .padding(.bottom, isActive ? -1 : 0)  // covers the strip's hairline
    }
    .overlay(alignment: .trailing) {  // separator between inactive tabs
      Rectangle()
        .fill(Color.primary.opacity(isActive || hovering ? 0 : 0.12))
        .frame(width: 1, height: 16)
    }
    .foregroundStyle(isActive ? .primary : .secondary)
    .contentShape(Rectangle())
    .onTapGesture(perform: activate)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.12), value: hovering)
    .contextMenu { TabContextMenu(tab: tab) }
  }
}

/// The soft highlight of HoverIconButtonStyle without its padding and lift: a
/// tab is too low for them, and the button's size must not change the title's width.
private struct TabCloseButtonStyle: ButtonStyle {
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(
        RoundedRectangle(cornerRadius: 4)
          .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : (hovering ? 0.10 : 0)))
      )
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .animation(.easeOut(duration: 0.12), value: hovering)
  }
}

/// Rendered from CommandRegistry (placement `.tabMenu`): built-in sections
/// first, then plugin contributions under Extensions — the same contract as
/// the selection context menu, so a plugin can add "Open Tab in Terminal"
/// with one manifest line.
struct TabContextMenu: View {
  let tab: TabState
  @Environment(CommandRegistry.self) private var registry

  private static let sections: [CommandSection] = [.primary, .info, .destructive, .extensions]

  var body: some View {
    let pane = tab.activePane
    ForEach(Array(Self.sections.enumerated()), id: \.offset) { index, section in
      let commands = registry.commands(placement: .tabMenu, in: section)
      if !commands.isEmpty {
        if index > 0 { Divider() }
        ForEach(commands, id: \.id) { descriptor in
          Button(descriptor.title) { registry.perform(descriptor.id, pane: pane, surface: .tab) }
            .disabled(!registry.isEnabled(descriptor.id, pane: pane, surface: .tab))
        }
        if section == .destructive {
          Button(registry.title(for: .closeTab)) { registry.perform(.closeTab, pane: pane) }
        }
      }
    }
  }
}

/// Reports scroll-wheel deltas that land over this view's bounds (the strip
/// consumes them; the monitor view never hit-tests, so it sits behind the tabs).
struct ScrollWheelCatcher: View {
  let onScroll: (CGFloat) -> Void

  /// A mouse wheel reports lines, a trackpad points: lines are scaled to points.
  private static let pointsPerLine: CGFloat = 12

  var body: some View {
    LocalEventMonitor(mask: .scrollWheel) { event, view in
      let point = view.convert(event.locationInWindow, from: nil)
      guard view.bounds.contains(point) else { return event }
      var delta = event.scrollingDeltaX != 0 ? event.scrollingDeltaX : event.scrollingDeltaY
      if !event.hasPreciseScrollingDeltas { delta *= Self.pointsPerLine }
      if delta != 0 { DispatchQueue.main.async { onScroll(delta) } }
      return nil
    }
  }
}
