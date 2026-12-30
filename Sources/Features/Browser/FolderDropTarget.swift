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
        .transferDrop(into: destination, pane: model, targeted: $targeted)
    } else {
      content
    }
  }
}

/// Files dropped onto a folder's row, cell or path segment: a transfer into it.
/// A delegate, not `dropDestination`, which always shows the copy badge, also
/// for a drag that moves.
struct TransferDropDelegate: DropDelegate {
  let pane: PaneModel
  /// Nil: nothing can be dropped here (archives are read-only).
  let destination: URL?
  @Binding var targeted: Bool

  func validateDrop(info: DropInfo) -> Bool {
    destination != nil && info.hasItemsConforming(to: DragDrop.fileTypes)
  }

  private var effect: DragDrop.Effect {
    guard let destination else { return .refused }
    return pane.dropEffect(of: DragDrop.dragPasteboard, into: destination)
  }

  func dropEntered(info: DropInfo) { targeted = effect != .refused }
  func dropExited(info: DropInfo) { targeted = false }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let effect = self.effect
    // The keys change under a resting pointer: a highlight says "drop here".
    let isWelcome = effect != .refused
    if targeted != isWelcome { targeted = isWelcome }
    return effect.proposal(
      allowedBy: DragDrop.allowedOperations(on: DragDrop.dragPasteboard))
  }

  func performDrop(info: DropInfo) -> Bool {
    targeted = false
    guard let destination, effect != .refused else { return false }
    let providers = info.itemProviders(for: DragDrop.fileTypes)
    let keys = pane.input()  // released by the time the items are read
    DragDrop.receive(providers) { pane.handleDrop($0, into: destination, keys: keys) }
    return true
  }
}

extension View {
  func transferDrop(into destination: URL?, pane: PaneModel, targeted: Binding<Bool>) -> some View {
    onDrop(
      of: DragDrop.fileTypes,
      delegate: TransferDropDelegate(pane: pane, destination: destination, targeted: targeted),
      highlight: targeted)
  }
}
