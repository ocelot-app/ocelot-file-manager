import SwiftUI
import UniformTypeIdentifiers

/// Browser-style tab strip under the toolbar. Tabs have a fixed minimum width
/// (titles stay readable); when they overflow, ‹ › buttons page the strip and
/// the active tab is always scrolled into view. Click activates, × closes, +
/// (pinned at the right) opens a tab at the current folder. Tabs reorder by
/// drag; folders dropped on a tab or on + open NEW tabs at that position
/// (a drop never replaces the tab's folder; files are ignored).
///
/// Scrolling is a manual offset over a plain HStack, not a ScrollView: the
/// drop targets use the older `onDrop` API (`dropDestination` proved
/// unreliable here) and must stay in a plain container: a ScrollView
/// swallowed the drops.
struct TabBarView: View {
  @Bindable var window: WindowState
  @Environment(\.layoutDirection) private var layoutDirection

  static let dropTypes: [UTType] = [
    DragDrop.tabType, DragDrop.pathsType, .fileURL, .utf8PlainText, .plainText,
  ]
  static let tabMinWidth: CGFloat = 130
  static let tabMaxWidth: CGFloat = 240
  static let stripHeight: CGFloat = 32

  @State private var offset: CGFloat = 0
  @State private var contentWidth: CGFloat = 0
  @State private var viewportWidth: CGFloat = 0
  @State private var tabFrames: [TabState.ID: CGRect] = [:]

  private var maxOffset: CGFloat { max(0, contentWidth - viewportWidth) }
  private var rightToLeft: Bool { layoutDirection == .rightToLeft }
  private var overflowing: Bool { contentWidth > viewportWidth + 1 }

  var body: some View {
    HStack(spacing: 0) {
      GeometryReader { viewport in
        strip
          .offset(x: -offset)
          .frame(width: viewport.size.width, alignment: .leading)
          .clipped()
          // Trackpad swipe / mouse wheel over the strip scrolls it (background, so
          // clicks and drops still reach the tabs).
          .background(ScrollWheelCatcher { delta in scroll(by: delta) })
          .onAppear { viewportWidth = viewport.size.width }
          .onChange(of: viewport.size.width) { _, width in
            viewportWidth = width
            clampOffset()
          }
      }
      .frame(height: Self.stripHeight)
      if overflowing {  // both pagers together at the trailing end
        pager(symbol: "chevron.backward", enabled: offset > 0.5, help: "Previous Tabs") {
          page(by: -1)
        }
        pager(symbol: "chevron.forward", enabled: offset < maxOffset - 0.5, help: "Next Tabs") {
          page(by: 1)
        }
      }
      PlusDropSlot(window: window)
    }
    .padding(.leading, 6)
    .frame(height: Self.stripHeight)
    .background(alignment: .bottom) { Divider() }  // drawn UNDER the tabs: the active tab covers it
    .background(.bar)
    .onChange(of: window.activeTabID) { _, id in ensureVisible(id) }
    .onChange(of: contentWidth) { _, _ in
      clampOffset()
      ensureVisible(window.activeTabID)
    }
    .onPreferenceChange(TabFramesKey.self) { tabFrames = $0 }
    .onPreferenceChange(ContentWidthKey.self) { contentWidth = $0 }
  }

  /// The tabs themselves, laid out at their natural width (never squeezed).
  private var strip: some View {
    HStack(spacing: 0) {
      ForEach(window.tabs) { tab in
        TabDropSlot(window: window, tab: tab)
          .allowsHitTesting(isVisible(tab.id))  // clipped-away tabs must not catch clicks or drops
          .background(
            GeometryReader { geo in
              Color.clear.preference(
                key: TabFramesKey.self, value: [tab.id: geo.frame(in: .named("tabStrip"))])
            })
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .coordinateSpace(name: "tabStrip")
    .background(
      GeometryReader { geo in
        Color.clear.preference(key: ContentWidthKey.self, value: geo.size.width)
      }
    )
    .animation(.easeOut(duration: 0.18), value: window.tabs.map(\.id))
  }

  private func pager(
    symbol: String, enabled: Bool, help: LocalizedStringKey, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .semibold))
        // hover box 24 pt: same as the breadcrumb icons, clear of the strip edges
        .frame(width: 16, height: 16)
    }
    .buttonStyle(HoverIconButtonStyle())
    .disabled(!enabled)
    .help(help)
  }

  /// `offset` counts in reading order, as SwiftUI mirrors `.offset(x:)` in a
  /// right-to-left layout, while measured frames stay in screen coordinates
  /// (x from the left). This puts a tab's frame in the offset's terms.
  static func readingOrder(_ frame: CGRect, contentWidth: CGFloat, rightToLeft: Bool) -> CGRect {
    guard rightToLeft else { return frame }
    var mirrored = frame
    mirrored.origin.x = contentWidth - frame.maxX
    return mirrored
  }

  private func tabFrame(_ id: TabState.ID) -> CGRect? {
    tabFrames[id].map {
      Self.readingOrder($0, contentWidth: contentWidth, rightToLeft: rightToLeft)
    }
  }

  private func isVisible(_ id: TabState.ID) -> Bool {
    guard let frame = tabFrame(id) else { return true }
    return frame.maxX - offset > 0 && frame.minX - offset < viewportWidth
  }

  private func page(by direction: Int) {
    let step = max(Self.tabMinWidth, viewportWidth - Self.tabMinWidth / 2)
    withAnimation(.easeOut(duration: 0.2)) {
      offset = min(maxOffset, max(0, offset + CGFloat(direction) * step))
    }
  }

  /// Wheel/trackpad: positive delta = content moves right (AppKit already applies
  /// the natural-scrolling preference); in a right-to-left layout the strip
  /// starts at the right, so moving it right goes further along.
  private func scroll(by delta: CGFloat) {
    guard overflowing else { return }
    let along = rightToLeft ? delta : -delta
    offset = min(maxOffset, max(0, offset + along))
  }

  private func clampOffset() {
    let clamped = min(maxOffset, max(0, offset))
    if clamped != offset { offset = clamped }
  }

  /// Minimal scroll that brings the tab fully into the viewport.
  private func ensureVisible(_ id: TabState.ID?) {
    guard let id, let frame = tabFrame(id), viewportWidth > 0 else { return }
    var target = offset
    if frame.minX < offset { target = frame.minX }
    if frame.maxX > offset + viewportWidth { target = frame.maxX - viewportWidth }
    target = min(maxOffset, max(0, target))
    guard target != offset else { return }
    withAnimation(.easeOut(duration: 0.2)) { offset = target }
  }

  private struct TabFramesKey: PreferenceKey {
    static let defaultValue: [TabState.ID: CGRect] = [:]
    static func reduce(value: inout [TabState.ID: CGRect], nextValue: () -> [TabState.ID: CGRect]) {
      value.merge(nextValue()) { $1 }
    }
  }

  private struct ContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
      value = max(value, nextValue())
    }
  }
}

/// A tab plus its drop behaviour and feedback: while targeted, the tab slides
/// right and an accent insertion bar marks where the dragged tab/folder lands.
private struct TabDropSlot: View {
  @Bindable var window: WindowState
  let tab: TabState
  @State private var targeted = false

  var body: some View {
    HStack(spacing: 0) {
      InsertionBar(visible: targeted)
      TabItemView(
        tab: tab,
        isActive: tab.id == window.activeTabID,
        canClose: window.tabs.count > 1,
        activate: { window.activate(tab.id) },
        close: { window.close(tab) }
      )
      .onDrag { DragDrop.tabProvider(for: tab.id) }
    }
    .padding(.leading, targeted ? 6 : 0)
    .animation(.easeOut(duration: 0.15), value: targeted)
    .onDrop(of: TabBarView.dropTypes, isTargeted: $targeted) { providers in
      TabBarView.handle(providers) { dropped in
        if let moving = dropped.tabID {  // reorder: insert before this tab
          window.move(moving, before: tab.id)
        } else {
          let index = window.index(of: tab.id) ?? window.tabs.count
          TabBarView.openTabs(window, for: dropped, at: index)  // folders → new tabs here
        }
      }
      return true
    }
  }
}

private struct PlusDropSlot: View {
  @Bindable var window: WindowState
  @State private var targeted = false

  var body: some View {
    HStack(spacing: 0) {
      InsertionBar(visible: targeted)
      Button {
        window.newTab()
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 12, weight: .semibold))
          .frame(width: 16, height: 16)
      }
      .buttonStyle(HoverIconButtonStyle())
      .help("New Tab (⌘T)")
      .padding(.horizontal, 6)
    }
    .padding(.leading, targeted ? 6 : 0)
    .animation(.easeOut(duration: 0.15), value: targeted)
    .onDrop(of: TabBarView.dropTypes, isTargeted: $targeted) { providers in
      TabBarView.handle(providers) { dropped in
        if let moving = dropped.tabID {
          window.moveToEnd(moving)
          return
        }
        TabBarView.openTabs(window, for: dropped, at: window.tabs.count)
      }
      return true
    }
  }
}

private struct InsertionBar: View {
  let visible: Bool
  var body: some View {
    RoundedRectangle(cornerRadius: 1)
      .fill(Color.accentColor)
      .frame(width: 2, height: 20)
      .opacity(visible ? 1 : 0)
      .padding(.trailing, visible ? 4 : 0)
  }
}

extension TabBarView {
  /// Each dropped folder opens its own tab at `index`; files are ignored. The
  /// folder check stats the disk, so it runs off the main actor: a folder on
  /// a dead share must not freeze the window.
  @MainActor
  static func openTabs(_ window: WindowState, for dropped: DroppedItems, at index: Int) {
    let urls = dropped.urls
    Task { @MainActor in
      let folders = await Task.detached(priority: .userInitiated) {
        urls.filter { FSAccess.isReadableDirectory($0) }
      }.value
      var position = index
      for folder in folders {
        window.newTab(startingAt: folder, at: position)
        position += 1
      }
    }
  }

  static func handle(
    _ providers: [NSItemProvider], _ action: @escaping @MainActor (DroppedItems) -> Void
  ) {
    Task { @MainActor in
      let dropped = await DragDrop.extract(from: providers)
      action(dropped)
    }
  }
}
