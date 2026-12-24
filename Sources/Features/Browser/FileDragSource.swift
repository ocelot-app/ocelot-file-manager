import SwiftUI

extension View {
  /// A drag that starts on this cell carries its item, or the whole
  /// selection when the item is selected (icon view and gallery strip).
  func fileDragSource(_ item: FileItem, in model: PaneModel) -> some View {
    onDrag {
      DragDrop.provider(
        for: model.dragURLs(startingAt: item),
        localCopy: { [model] url in try await model.localCopyForDrag(url) })
    }
    .modifier(FileDragOperations())
  }
}

/// What the drag may do: anything inside Ocelot, a copy in other apps, as in
/// the list view. SwiftUI allows a copy only unless told otherwise, and then
/// shows "+" over every target. Before macOS 26 it cannot be told: the "+"
/// stays there, and the drop still moves.
private struct FileDragOperations: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      content.dragConfiguration(Self.configuration)
    } else {
      content
    }
  }

  @available(macOS 26.0, *)
  private static var configuration: DragConfiguration {
    var inside = DragConfiguration.OperationsWithinApp(allowCopy: true, allowMove: true)
    inside.allowAlias = true  // ⌥⌘
    return DragConfiguration(
      operationsWithinApp: inside,
      operationsOutsideApp: DragConfiguration.OperationsOutsideApp(allowCopy: true))
  }
}
