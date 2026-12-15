import SwiftUI

/// Drop onto a folder item or a link to one (grid cell): highlight ring + transfer into it.
/// Other items are not drop targets (the pane background handles those drops).
struct FolderDropTarget: ViewModifier {
  let model: PaneModel
  let item: FileItem
  @State private var targeted = false

  func body(content: Content) -> some View {
    if let destination = PaneModel.dropDestination(for: item) {
      content
        .overlay {
          RoundedRectangle(cornerRadius: 6)
            .stroke(Color.accentColor, lineWidth: 2)
            .opacity(targeted ? 1 : 0)
            .allowsHitTesting(false)
        }
        .dropDestination(for: DroppedItems.self) { items, _ in
          model.handleDrop(DroppedItems.merge(items), into: destination)
        } isTargeted: {
          targeted = $0
        }
    } else {
      content
    }
  }
}
