import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What a drag brings to a target that takes folders only: the tab bar, which
/// opens them, and the title of Favorites, which keeps them. Whether an item
/// is a folder needs a stat that a dead share never returns from: so the items
/// are looked at once per drag, in the background, and the next move of the
/// pointer sees the answer.
@MainActor
final class FolderDrag {
  static let shared = FolderDrag()

  enum Content: Equatable {
    /// The disk has not answered yet.
    case pending
    /// A tab on its way to another place in the bar.
    case tab
    /// The folders among the dragged items; empty when there are only files.
    case folders([URL])
  }

  private let probe: @Sendable ([URL]) -> [URL]
  private var drag: DropVolumes.Drag?
  private var content = Content.pending

  init(probe: @escaping @Sendable ([URL]) -> [URL] = { FSAccess.browsableFolders(among: $0) }) {
    self.probe = probe
  }

  func content(of pasteboard: NSPasteboard) -> Content {
    let drag = DropVolumes.Drag(pasteboard)
    guard drag != self.drag else { return content }
    self.drag = drag
    if DragDrop.carriesTab(pasteboard) {
      content = .tab
      return content
    }
    let files = DragDrop.droppedItems(on: pasteboard).urls.filter(\.isFileURL)
    guard let first = files.first else {  // text, archive entries, server items
      content = .folders([])
      return content
    }
    content = .pending
    let probe = probe
    Task {
      // A disk that sleeps needs seconds to wake; one that is dead has no folder to offer.
      let folders = try? await NetworkIO.run(timeout: NetworkIO.statTimeout, path: first.path) {
        probe(files)
      }
      guard drag == self.drag else { return }  // the answer is for a drag that is over
      content = .folders(folders ?? [])
    }
    return content
  }
}

/// Takes folders, and tabs where `moveTab` is given; refuses the rest while the
/// pointer is still over the target, so that nothing looks taken and is not.
/// Files beside a folder are left out, the folder is taken.
struct FolderOnlyDropDelegate: DropDelegate {
  static let types: [UTType] = [.utf8PlainText, .plainText, DragDrop.tabType] + DragDrop.fileTypes

  @Binding var targeted: Bool
  var moveTab: ((TabState.ID) -> Void)?
  let takeFolders: ([URL]) -> Void

  private var content: FolderDrag.Content { FolderDrag.shared.content(of: DragDrop.dragPasteboard) }

  /// Until the disk has answered nothing is promised.
  private var isWelcome: Bool {
    switch content {
    case .pending: return false
    case .tab: return moveTab != nil
    case .folders(let folders): return !folders.isEmpty
    }
  }

  func dropEntered(info: DropInfo) { targeted = isWelcome }
  func dropExited(info: DropInfo) { targeted = false }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let isWelcome = self.isWelcome
    if targeted != isWelcome { targeted = isWelcome }
    return DropProposal(operation: isWelcome ? .copy : .forbidden)
  }

  func performDrop(info: DropInfo) -> Bool {
    targeted = false
    guard isWelcome else { return false }
    if case .folders(let folders) = content {
      takeFolders(folders)
      return true
    }
    DragDrop.receive(info.itemProviders(for: Self.types)) { dropped in
      if let tab = dropped.tabID { moveTab?(tab) }
    }
    return true
  }
}
