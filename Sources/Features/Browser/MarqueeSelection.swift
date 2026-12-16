import SwiftUI

/// Where the cells of a lazy grid or strip are, in its scroll content's
/// coordinates, and where that content sits in the scroll view. A plain
/// reference, not observed: frames change on every layout and must not
/// re-render the grid.
@MainActor
final class CellFrames {
  var frames: [FileItem.ID: CGRect] = [:]
  /// The content's frame in the scroll view (its origin moves with scrolling).
  var content: CGRect = .zero
  var viewport: CGSize = .zero
  /// A rubber band is being dragged: the view must not scroll to the selection.
  var isDragging = false
}

extension View {
  /// Reports this cell's frame for rubber-band selection. A lazy grid drops
  /// cells that scroll out of sight; their frame goes with them, or a zoom,
  /// resize or re-sort would leave it where the cell no longer is.
  func marqueeCell(_ id: FileItem.ID, in frames: CellFrames) -> some View {
    onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named(MarqueeSelection.contentSpace))
    } action: { frame in
      frames.frames[id] = frame
    }
    .onDisappear { frames.frames[id] = nil }
  }

  /// The scroll view around a MarqueeSelection: names its space and measures it.
  func marqueeViewport(_ frames: CellFrames) -> some View {
    onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      frames.viewport = $0
    }
    .coordinateSpace(.named(MarqueeSelection.viewportSpace))
  }
}

/// Rubber-band selection over the cells of a lazy grid or strip: a drag that
/// starts between cells draws a rectangle and selects the cells it touches
/// (⇧ adds, ⌘ toggles), scrolling while the pointer is past an edge. The
/// gesture sits on the background, which only the gaps between cells reach,
/// so a drag that starts on a cell stays that cell's drag-and-drop.
struct MarqueeSelection: ViewModifier {
  let model: PaneModel
  let frames: CellFrames
  let axis: Axis
  /// Scrolls an item into view (the caller's ScrollViewReader).
  let scrollTo: (FileItem.ID, UnitPoint) -> Void
  let onBegin: () -> Void

  static let contentSpace = "marquee.content"
  static let viewportSpace = "marquee.viewport"
  /// A click is not a drag: below this the empty-area click clears the selection.
  static let minimumDrag: CGFloat = 3
  /// How close to an edge the pointer starts the scrolling.
  static let edgeZone: CGFloat = 16
  /// One item further per tick while the pointer stays past an edge.
  static let autoscrollTick = Duration.milliseconds(60)

  private struct Drag {
    let start: CGPoint
    let base: Set<FileItem.ID>
    let mode: Marquee.Mode
    /// The listing's order when the drag began, for stepping while scrolling.
    let order: [FileItem.ID]
    let index: [FileItem.ID: Int]
    var rect: CGRect
    /// The pointer in the scroll view: it stays put while the content scrolls.
    var pointer: CGPoint
  }

  @Environment(\.layoutDirection) private var layoutDirection
  @State private var drag: Drag?
  @State private var autoscroll: Task<Void, Never>?

  func body(content: Content) -> some View {
    content
      .background {
        Color.clear.contentShape(Rectangle()).gesture(gesture)
      }
      .overlay {
        // The rectangle is in screen coordinates (x from the left), as the
        // drag and the cell frames are; `.offset` would be mirrored in a
        // right-to-left layout, so this layer is always left to right.
        if let rect = drag?.rect {
          Rectangle()
            .fill(Color.accentColor.opacity(0.15))
            .overlay(Rectangle().stroke(Color.accentColor.opacity(0.8), lineWidth: 1))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
        }
      }
      .onGeometryChange(for: CGRect.self) { proxy in
        proxy.frame(in: .named(Self.viewportSpace))
      } action: { frame in
        frames.content = frame
      }
      .coordinateSpace(.named(Self.contentSpace))
      .onDisappear { finish() }
  }

  private var gesture: some Gesture {
    DragGesture(minimumDistance: Self.minimumDrag, coordinateSpace: .named(Self.contentSpace))
      .onChanged { value in
        if drag == nil { begin(at: value.startLocation) }
        update(to: value.location)
      }
      .onEnded { _ in finish() }
  }

  private func begin(at start: CGPoint) {
    onBegin()
    let order = model.items.map(\.id)
    let listed = Set(order)
    frames.frames = frames.frames.filter { listed.contains($0.key) }  // gone items
    let mode = Marquee.Mode(command: InputState.isCommandDown, shift: InputState.isShiftDown)
    var index: [FileItem.ID: Int] = [:]
    for (position, id) in order.enumerated() { index[id] = position }
    frames.isDragging = true
    drag = Drag(
      start: start, base: mode == .replace ? [] : model.selection, mode: mode, order: order,
      index: index, rect: .zero, pointer: .zero)
  }

  /// `point` is in content coordinates.
  private func update(to point: CGPoint) {
    guard var current = drag else { return }
    current.rect = Marquee.rect(from: current.start, to: point)
    current.pointer = CGPoint(x: point.x + frames.content.minX, y: point.y + frames.content.minY)
    drag = current
    let selection = Marquee.selection(
      base: current.base, hits: Marquee.hits(current.rect, in: frames.frames), mode: current.mode)
    if selection != model.selection { model.selection = selection }
    if autoscroll == nil, edge(of: current.pointer) != nil { startAutoscroll() }
  }

  private func finish() {
    frames.isDragging = false
    autoscroll?.cancel()
    autoscroll = nil
    drag = nil
  }

  /// -1 past the leading/top edge, +1 past the trailing/bottom one, nil inside.
  /// The pointer is in screen coordinates: in a right-to-left strip the
  /// leading edge is the right one.
  private func edge(of pointer: CGPoint) -> Int? {
    let position = axis == .vertical ? pointer.y : pointer.x
    let length = axis == .vertical ? frames.viewport.height : frames.viewport.width
    let side: Int
    if position < Self.edgeZone {
      side = -1
    } else if position > length - Self.edgeZone {
      side = 1
    } else {
      return nil
    }
    let mirrored = axis == .horizontal && layoutDirection == .rightToLeft
    return mirrored ? -side : side
  }

  /// While the pointer stays past an edge, one item further per tick; the
  /// content moves under the still pointer, so the rectangle follows it.
  private func startAutoscroll() {
    autoscroll = Task { @MainActor in
      while !Task.isCancelled, let current = drag, let direction = edge(of: current.pointer) {
        step(direction, current)
        try? await Task.sleep(for: Self.autoscrollTick)
        guard let moved = drag else { break }
        update(
          to: CGPoint(
            x: moved.pointer.x - frames.content.minX, y: moved.pointer.y - frames.content.minY))
      }
      autoscroll = nil
    }
  }

  /// Scrolls one item past the visible ones in `direction`.
  private func step(_ direction: Int, _ current: Drag) {
    let visible = CGRect(
      origin: CGPoint(x: -frames.content.minX, y: -frames.content.minY), size: frames.viewport)
    let shown = frames.frames.compactMap { id, frame in
      visible.intersects(frame) ? current.index[id] : nil
    }
    guard let edgeIndex = direction > 0 ? shown.max() : shown.min() else { return }
    let target = min(max(edgeIndex + direction, 0), current.order.count - 1)
    let anchor: UnitPoint =
      axis == .vertical
      ? (direction > 0 ? .bottom : .top) : (direction > 0 ? .trailing : .leading)
    scrollTo(current.order[target], anchor)
  }
}
