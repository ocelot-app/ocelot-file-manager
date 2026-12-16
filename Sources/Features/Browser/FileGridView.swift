import SwiftUI

/// Icon grid. Thumbnails load per cell in `.task(id:)` so scrolling cancels them.
/// Selection: a press selects at once, Cmd/Shift toggle, double-click opens;
/// a slow second click on the name of the selected item renames
/// (PaneModel.cellPressed / cellClicked); a drag between cells draws a rubber
/// band (MarqueeSelection). No TapGesture(count: 2) anywhere: its mere
/// presence delays the first click by the double-click interval.
struct FileGridView: View {
  @Bindable var model: PaneModel
  @Environment(\.layoutDirection) private var layoutDirection
  /// The grid takes the keyboard when clicked: a lazy grid has no keyboard navigation of its own.
  @FocusState private var focused: Bool
  /// Measured, for the number of columns ↑↓ move over.
  @State private var width: CGFloat = 0
  /// Measured: the grid fills it, so the empty area under the last row takes a rubber band.
  @State private var height: CGFloat = 0
  @State private var frames = CellFrames()

  private var minimumColumnWidth: CGFloat { model.iconSide + GridCell.horizontalPadding }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: minimumColumnWidth), spacing: Self.columnSpacing)],
          spacing: 12
        ) {
          let cut = model.clipboard.activeCutPaths
          ForEach(model.items) { item in
            cell(item, isCut: cut.contains(item.id))
          }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
        .modifier(
          MarqueeSelection(
            model: model, frames: frames, axis: .vertical,
            scrollTo: { proxy.scrollTo($0, anchor: $1) }, onBegin: { focused = true }))
      }
      .marqueeViewport(frames)
      .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
        width = size.width
        height = size.height
      }
      .onChange(of: model.selection) { _, selection in
        // Arrows, Home and End can move the selection out of sight; a click
        // lands on a visible cell, so this scrolls only as far as needed.
        guard !frames.isDragging, selection.count == 1, let id = selection.first else { return }
        proxy.scrollTo(id)
      }
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .contentShape(Rectangle())
    .onTapGesture {
      focused = true
      model.selection = []
    }
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], action: arrow)
    .onAppear { if model.isActivePane { focused = true } }
    .contextMenu { BackgroundContextMenu(model: model) }  // the empty area; cells have their own
  }

  private func cell(_ item: FileItem, isCut: Bool) -> some View {
    GridCell(
      item: item, side: model.iconSide, iconRevision: model.iconRevision,
      badge: model.badge(for: item),
      selected: model.selection.contains(item.id),
      renaming: model.renamingID == item.id,
      onCommitRename: { model.commitRename($0) },
      onCancelRename: { model.cancelRename() },
      onNameClick: {
        focused = true
        model.cellClicked(item, onName: true)
      }
    )
    .id(item.id)
    .marqueeCell(item.id, in: frames)
    // A right-click on a cell outside the selection is about that cell (as in GalleryView).
    .contextMenu {
      SelectionContextMenu(
        model: model, ids: model.selection.contains(item.id) ? model.selection : [item.id])
    }
    .opacity(isCut || item.isBrokenLink ? 0.5 : 1)
    .onDrag {
      DragDrop.provider(
        for: model.dragURLs(startingAt: item),
        localCopy: { [model] url in try await model.localCopyForDrag(url) })
    }
    .modifier(FolderDropTarget(model: model, item: item))
    // double-click = clickCount 2 inside
    .onTapGesture {
      focused = true
      model.cellClicked(item, onName: false)
    }
    // After the tap, not before: a simultaneous gesture runs alongside the
    // gestures INSIDE it; put inside, it would take the tap's click.
    .onLeftMousePress {
      focused = true
      model.cellPressed(item)
    }
  }

  /// ←→ step one item (the grid fills from the right in a right-to-left
  /// layout, so there ← is the next one), ↑↓ one row, Shift extends the
  /// selection; other modified arrows are the pane's (⌘← Back, ⌘↑ Up, ⌘↓ Open).
  private func arrow(_ press: KeyPress) -> KeyPress.Result {
    guard !model.isEditingText, press.modifiers.intersection([.command, .option, .control]).isEmpty
    else { return .ignored }
    let columns = Self.columnCount(width: width, minimum: minimumColumnWidth)
    let next = layoutDirection == .rightToLeft ? -1 : 1
    let offset: Int
    switch press.key {
    case .leftArrow: offset = -next
    case .rightArrow: offset = next
    case .upArrow: offset = -columns
    default: offset = columns
    }
    if press.modifiers.contains(.shift) {
      model.extendSelection(by: offset)
    } else {
      model.moveSelection(by: offset)
    }
    return .handled
  }

  static let padding: CGFloat = 12
  static let columnSpacing: CGFloat = 8

  /// The adaptive grid's layout: as many columns of at least `minimum` as the width holds.
  static func columnCount(width: CGFloat, minimum: CGFloat) -> Int {
    let available = width - 2 * padding
    guard available > 0, minimum > 0 else { return 1 }
    return max(1, Int((available + columnSpacing) / (minimum + columnSpacing)))
  }
}

private struct GridCell: View {
  let item: FileItem
  let side: CGFloat
  let iconRevision: Int
  let badge: (symbol: String, color: String)?
  let selected: Bool
  let renaming: Bool
  let onCommitRename: (String) -> Void
  let onCancelRename: () -> Void
  let onNameClick: () -> Void

  /// Room for the name under the icon.
  static let horizontalPadding: CGFloat = 24

  var body: some View {
    VStack(spacing: 6) {
      ItemThumbnail(item: item, side: side, iconRevision: iconRevision, rounded: true)
        .overlay(alignment: .bottomTrailing) {
          PluginBadge(badge: badge, size: max(10, side / 6))
        }

      if renaming {
        RenameField(
          original: item.name, isDirectory: item.isDirectory, itemSelected: selected,
          onCommit: onCommitRename, onCancel: onCancelRename
        )
        .font(.callout)
        .multilineTextAlignment(.center)
      } else {
        Text(NameDirection.plain(item.name))
          .font(side >= 96 ? .body : .callout)
          .lineLimit(2)
          .multilineTextAlignment(.center)
          .truncationMode(.middle)
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
          .foregroundStyle(selected ? Color.white : Color.primary)
          // The label's own tap wins over the cell's: a slow click here on the
          // selected item renames; the cell's double-tap still opens.
          .onTapGesture(perform: onNameClick)
        TagDotsView(tags: TagColors.colorTags(item.tagNames))
      }
    }
    .frame(width: side + Self.horizontalPadding)
    .padding(6)
    .background(
      selected ? Color.accentColor.opacity(0.15) : .clear,
      in: RoundedRectangle(cornerRadius: 8)
    )
    .contentShape(Rectangle())
    .onChange(of: selected) { _, now in
      if now { DebugProbes.mark("grid cell highlighted \(item.name)") }
    }
  }
}
