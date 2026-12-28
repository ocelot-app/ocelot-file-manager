import Quartz
import SwiftUI

/// Gallery (⌘5): large Quick Look preview on top, thumbnail filmstrip below.
struct GalleryView: View {
  @Bindable var model: PaneModel
  @Environment(CommandRegistry.self) private var registry

  private var current: FileItem? { model.selectedItems.first }

  var body: some View {
    VSplitView {
      Group {
        if let current {
          // The preview is an AppKit view that takes right-clicks itself:
          // it is handed the same menu as the strip's cell.
          QLPreviewViewRepresentable(url: current.url) { [model, registry] in
            NSHostingMenu(
              rootView: SelectionContextMenu(model: model, ids: model.selection)
                .environment(registry))
          }
        } else {
          ContentUnavailableView(
            "No Selection", systemImage: "photo",
            description: Text("Select a file to preview it."))
        }
      }
      .frame(minHeight: 160)
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      Filmstrip(model: model)
        .frame(minHeight: 112, idealHeight: 124, maxHeight: 160)
    }
    .background(LocalEventMonitor(mask: .keyDown) { event, view in key(event, in: view) })
  }

  /// Keys are read from the window, whoever holds the keyboard: the preview
  /// is an AppKit view, and while it (or any view outside SwiftUI) is first
  /// responder, SwiftUI key handlers never see a key. Text being edited keeps
  /// its keys; ⌥ and ⌃ combinations pass on.
  private func key(_ event: NSEvent, in view: NSView) -> NSEvent? {
    let flags = event.modifierFlags
    guard model.isActivePane, !Self.keyboardIsElsewhere(view.window?.firstResponder),
      flags.intersection([.option, .control]).isEmpty, let key = PaneKey(event: event)
    else { return event }
    let handled = model.handleGalleryKey(
      key.inReadingOrder(rightToLeft: view.userInterfaceLayoutDirection == .rightToLeft),
      command: flags.contains(.command), shift: flags.contains(.shift), registry: registry)
    return handled ? nil : event
  }
}

extension GalleryView {
  /// Another AppKit view holds the keyboard: text being edited, the sidebar's
  /// outline, another pane's list, a control. Its keys are not the gallery's
  /// (Delete in the sidebar must not trash the gallery's selection). The
  /// preview is an AppKit view of the gallery's own and keeps its keys.
  static func keyboardIsElsewhere(_ responder: NSResponder?) -> Bool {
    guard let view = responder as? NSView else { return false }
    if view is NSText { return true }
    if isInsidePreview(view) { return false }
    return view is NSTableView || view is NSControl
  }

  private static func isInsidePreview(_ view: NSView) -> Bool {
    var current: NSView? = view
    while let candidate = current {
      if candidate is QLPreviewView { return true }
      current = candidate.superview
    }
    return false
  }
}

private struct Filmstrip: View {
  @Bindable var model: PaneModel
  @FocusState private var focused: Bool
  /// Measured: the strip's content fills it, so its empty ends take a rubber band.
  @State private var viewport: CGSize = .zero
  @State private var frames = CellFrames()

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 8) {
          ForEach(model.items) { item in
            FilmstripCell(
              item: item, selected: model.selection.contains(item.id),
              iconRevision: model.iconRevision, badge: model.badge(for: item),
              renaming: model.renamingID == item.id,
              onCommitRename: { model.commitRename($0) },
              onCancelRename: { model.cancelRename() }
            )
            .id(item.id)
            .marqueeCell(item.id, in: frames)
            .fileDragSource(item, in: model)
            // Plain LazyHStack, not a Table. One single-click gesture only:
            // a double-click arrives as a second tap with clickCount 2.
            .onTapGesture { model.cellClicked(item, onName: false) }
            .onLeftMousePress { model.cellPressed(item) }  // after the tap (FileGridView)
            // A right-click on a cell outside the selection is about that cell.
            .contextMenu {
              SelectionContextMenu(
                model: model,
                ids: model.selection.contains(item.id) ? model.selection : [item.id])
            }
          }
        }
        .fileDragContainer(model)
        .padding(10)
        .frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .leading)
        .modifier(
          MarqueeSelection(
            model: model, frames: frames, axis: .horizontal,
            scrollTo: { proxy.scrollTo($0, anchor: $1) }, onBegin: {}))
      }
      .marqueeViewport(frames)
      .onGeometryChange(for: CGSize.self, of: { $0.size }) { viewport = $0 }
      .background(Color(nsColor: .controlBackgroundColor))
      .contextMenu { BackgroundContextMenu(model: model) }
      .focusable()
      .focusEffectDisabled()  // no blue focus ring around the strip
      .modifier(TakesKeyboard(model: model, focused: $focused))
      .onChange(of: model.selection) { _, selection in
        guard !frames.isDragging, let id = selection.first else { return }
        withAnimation { proxy.scrollTo(id, anchor: .center) }
      }
    }
  }
}

private struct FilmstripCell: View {
  let item: FileItem
  let selected: Bool
  let iconRevision: Int
  let badge: (symbol: String, color: String)?
  let renaming: Bool
  let onCommitRename: (String) -> Void
  let onCancelRename: () -> Void

  var body: some View {
    VStack(spacing: 3) {
      picture
      if renaming {
        RenameField(
          original: item.name, isDirectory: item.isDirectory, itemSelected: selected,
          onCommit: onCommitRename, onCancel: onCancelRename
        )
        .font(.caption)
        .multilineTextAlignment(.center)
        .frame(width: Self.renameFieldWidth)
      } else {
        Text(NameDirection.plain(item.name))  // caption, like the grid
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(width: Self.captionWidth)
          .foregroundStyle(selected ? Color.primary : Color.secondary)
      }
    }
    .padding(3)
    .background(
      selected ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6)
    )
    .help(NameDirection.plain(item.name))
    .onChange(of: selected) { _, now in
      if now { DebugProbes.mark("filmstrip cell highlighted \(item.name)") }
    }
  }

  private var picture: some View {
    ItemThumbnail(item: item, side: Self.thumbnailSide, iconRevision: iconRevision)
      .overlay(alignment: .bottomTrailing) {
        PluginBadge(badge: badge, size: 12)  // same plugin badge as list and grid
      }
      .padding(2)
      .overlay(
        RoundedRectangle(cornerRadius: 6).stroke(
          selected ? Color.accentColor : .clear, lineWidth: 2))
  }

  static let thumbnailSide: CGFloat = 72
  /// A caption a little wider than the thumbnail, so short names show whole.
  static let captionWidth: CGFloat = 84
  /// Wider while typing: a name is easier to edit when more of it shows.
  static let renameFieldWidth: CGFloat = 160
}

/// Quick Look preview host. Teardown rule:
/// `QLPreviewView.close()` must run exactly once and while the view is still
/// in a window — calling it from `dismantleNSView` (after SwiftUI pulled the
/// view out, during NSHostingView deinit) hits a QuickLook assertion in
/// `deactivate`. So the view closes itself in `viewWillMove(toWindow: nil)`,
/// `shouldCloseWithWindow` is off (no second, automatic close), and dismantle
/// only closes if that never happened.
struct QLPreviewViewRepresentable: NSViewRepresentable {
  let url: URL
  /// The menu a right-click on the preview opens (nil: Quick Look's own).
  var contextMenu: (@MainActor () -> NSMenu)? = nil

  func makeNSView(context: Context) -> ManagedQLPreviewView {
    let view = ManagedQLPreviewView(frame: .zero, style: .normal) ?? ManagedQLPreviewView()
    view.contextMenu = contextMenu
    view.autostarts = false
    view.shouldCloseWithWindow = false
    view.previewItem = url as NSURL
    return view
  }

  func updateNSView(_ view: ManagedQLPreviewView, context: Context) {
    view.contextMenu = contextMenu
    guard !view.isClosed else { return }
    let currentURL = (view.previewItem as? NSURL) as URL?
    guard currentURL?.standardizedFileURL != url.standardizedFileURL else { return }
    view.previewItem = url as NSURL
  }

  static func dismantleNSView(_ view: ManagedQLPreviewView, coordinator: ()) {
    // Only while still attached: a detached view (root hosting view being
    // deallocated) is exactly the state where QuickLook's deactivate asserts;
    // QuickLook releases its own resources on dealloc in that case.
    if view.window != nil { view.closeOnce() }
  }
}

final class ManagedQLPreviewView: QLPreviewView {
  private(set) var isClosed = false
  var contextMenu: (@MainActor () -> NSMenu)?

  override func menu(for event: NSEvent) -> NSMenu? {
    contextMenu?() ?? super.menu(for: event)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    // leaving the window: close while still attached
    if newWindow == nil, window != nil { closeOnce() }
    super.viewWillMove(toWindow: newWindow)
  }

  func closeOnce() {
    guard !isClosed else { return }
    isClosed = true
    close()
  }
}
