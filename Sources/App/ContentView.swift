import SwiftUI

struct ContentView: View {
  @Bindable var window: WindowState
  let sidebar: SidebarModel
  @Environment(CommandRegistry.self) private var registry
  @Environment(ProExtensions.self) private var proExtensions

  private var model: PaneModel { window.activePane }
  @AppStorage("inspectorWidth") private var inspectorWidth: Double = Layout.inspectorDefaultWidth

  private enum Layout {
    static let sidebarMinWidth: CGFloat = 180
    static let sidebarIdealWidth: CGFloat = 230
    static let sidebarMaxWidth: CGFloat = 400
    static let fileAreaMinWidth: CGFloat = 320
    static let inspectorDefaultWidth = 290.0
    static let inspectorWidthRange = 240.0...480.0
    static let windowMinWidth: CGFloat = 900
    static let windowMinHeight: CGFloat = 560
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $window.sidebarVisibility) {
      SidebarView(pane: model, model: sidebar)
        .navigationSplitViewColumnWidth(
          min: Layout.sidebarMinWidth, ideal: Layout.sidebarIdealWidth, max: Layout.sidebarMaxWidth)
    } detail: {
      VStack(spacing: 0) {
        NoticeBannersView(window: window)
        TabBarView(window: window)
        Divider()
        // Properties panel: a plain split beside the FILE AREA only, flush with
        // the file list, never under the toolbar or the tab strip (SwiftUI's
        // `.inspector` column spans the whole detail height).
        HStack(spacing: 0) {
          // Only the active tab's panes are in the hierarchy; models persist in TabState.
          PanesContainerView(tab: window.activeTab)
            .id(window.activeTab.id)
            .frame(minWidth: Layout.fileAreaMinWidth, maxWidth: .infinity, maxHeight: .infinity)
          if window.inspectorPresented {
            // Hairline + invisible drag handle (HSplitView drew a thick dark divider).
            ResizeHandle(width: $inspectorWidth, range: Layout.inspectorWidthRange)
            InfoPanelView(pane: model, close: { window.inspectorPresented = false })
              .id(model.id)
              .frame(width: inspectorWidth)
              .frame(maxHeight: .infinity)
          }
        }
        if let strip = proExtensions.windowAccessory?.view(for: window, pane: model) {
          Divider()
          strip
        }
      }
      // On the detail column, not the split view: there SwiftUI puts no
      // flexible space of its own before the search field, so the toolbar's
      // one flexible space aligns the buttons to the trailing edge.
      .modifier(BrowserToolbar(window: window, registry: registry))
    }
    // Toolbar, sidebar, menus follow the tab's ACTIVE pane even when keyboard
    // focus sits in a breadcrumb text field (focusedValue vanishes there).
    .focusedSceneValue(\.activePane, model)
    .frame(minWidth: Layout.windowMinWidth, minHeight: Layout.windowMinHeight)
    .sheet(isPresented: $window.welcomePresented) { WelcomeView() }
    .sheet(
      item: Binding(
        get: { model.operations.pending },
        set: {
          if $0 == nil { model.operations.dismissPending() } else { model.operations.pending = $0 }
        })
    ) { pending in
      ConflictSheetView(pending: pending)
        .interactiveDismissDisabled()
    }
    .alert(
      "Replace Without the Trash?",
      isPresented: Binding(
        get: { model.operations.pendingPermanentReplace != nil },
        set: { if !$0 { model.operations.answerPermanentReplace(false) } }),
      presenting: model.operations.pendingPermanentReplace
    ) { _ in
      Button("Replace", role: .destructive) { model.operations.answerPermanentReplace(true) }
      // Without a Trash the replaced item is gone for good: Return keeps it.
      Button("Cancel", role: .cancel) { model.operations.answerPermanentReplace(false) }
        .keyboardShortcut(.defaultAction)
    } message: { question in
      Text(question.message)
    }
    // App-wide reports are presented once per window, not once per pane.
    .alert(
      "Transfer Report",
      isPresented: Binding(
        get: { model.operations.alertMessage != nil },
        set: { if !$0 { model.operations.alertMessage = nil } })
    ) {
      Button("OK", role: .cancel) { model.operations.alertMessage = nil }
    } message: {
      Text(model.operations.alertMessage ?? "")
    }
    .alert(
      "Undo Failed",
      isPresented: Binding(
        get: { model.undo.lastError != nil },
        set: { if !$0 { model.undo.lastError = nil } })
    ) {
      Button("OK", role: .cancel) { model.undo.lastError = nil }
    } message: {
      Text(model.undo.lastError ?? "")
    }
    .navigationTitle(NameDirection.plain(model.title))
  }
}

/// 1 pt divider with an 8 pt grab zone; dragging left widens the trailing panel.
private struct ResizeHandle: View {
  @Binding var width: Double
  let range: ClosedRange<Double>
  @State private var startWidth: Double?
  /// The resize cursor is on the stack: closing the panel under the pointer
  /// gives no hover-exit, so it is popped on disappear too.
  @State private var cursorPushed = false
  @Environment(\.layoutDirection) private var layoutDirection

  var body: some View {
    Divider()
      .frame(maxHeight: .infinity)
      .overlay {
        Color.clear
          .frame(width: 8)
          .contentShape(Rectangle())
          .onHover { inside in
            if inside, !cursorPushed {
              NSCursor.resizeLeftRight.push()
              cursorPushed = true
            } else if !inside, cursorPushed {
              NSCursor.pop()
              cursorPushed = false
            }
          }
          .onDisappear {
            if cursorPushed { NSCursor.pop() }
            cursorPushed = false
          }
          // Global coordinates: the handle itself moves while the panel resizes,
          // so a local translation feeds back on itself (the window "shook").
          .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
              .onChanged { value in
                let base = startWidth ?? width
                startWidth = base
                // The panel is on the trailing side: dragging towards it narrows it.
                let towardsPanel =
                  layoutDirection == .rightToLeft
                  ? -value.translation.width : value.translation.width
                width = min(range.upperBound, max(range.lowerBound, base - towardsPanel))
              }
              .onEnded { _ in startWidth = nil }
          )
      }
  }
}
