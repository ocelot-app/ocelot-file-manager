import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

extension View {
  /// The view around the cells: a drag that starts on a selected cell takes
  /// the whole selection, each item on its own, so other apps get them all.
  @ViewBuilder
  func fileDragContainer(_ model: PaneModel) -> some View {
    if #available(macOS 26.0, *) {
      dragContainer(for: DraggedFile.self) { (ids: [FileItem.ID]) in model.draggedFiles(ids) }
        .dragContainerSelection(Array(model.selection))
        .dragConfiguration(.files)
    } else {
      self
    }
  }

  /// A cell inside a `fileDragContainer`. Before macOS 26 SwiftUI drags one
  /// item only: Ocelot's own targets read the whole selection from it, other
  /// apps get the first file, and the pointer shows "+" also for a move.
  @ViewBuilder
  func fileDragSource(_ item: FileItem, in model: PaneModel) -> some View {
    if #available(macOS 26.0, *) {
      draggable(containerItemID: item.id)
    } else {
      onDrag {
        DragDrop.provider(
          for: model.dragURLs(startingAt: item),
          localCopy: { [model] url in try await model.localCopyForDrag(url) })
      }
    }
  }
}

@available(macOS 26.0, *)
extension DragConfiguration {
  /// Anything inside Ocelot, a copy in other apps, as in the list view.
  /// SwiftUI allows a copy only unless told otherwise, and then shows "+".
  fileprivate static var files: DragConfiguration {
    DragConfiguration(
      operationsWithinApp: OperationsWithinApp(allowCopy: true, allowMove: true),
      operationsOutsideApp: OperationsOutsideApp(allowCopy: true))
  }
}

/// One item of a drag: its URL when it is a file on disk, a file made when
/// it is dropped when it is not (an archive entry), and always the private
/// payload Ocelot's own targets read.
struct DraggedFile: Transferable, Identifiable, Sendable {
  let id: FileItem.ID
  let url: URL
  let name: String
  let isDirectory: Bool
  let promised: PromisedDrag

  /// What `DragConfiguration.files` comes to. No alias: SwiftUI takes the
  /// request for one and leaves it out of what the drag allows.
  private static let operations: NSDragOperation = [.move, .copy]

  static var transferRepresentation: some TransferRepresentation {
    ProxyRepresentation(exporting: \.url)
      .exportingCondition { $0.url.isFileURL }
    DataRepresentation(exportedContentType: DragDrop.pathsType) { file in
      guard let payload = DragDrop.encodeInternal([file.url], allowing: DraggedFile.operations)
      else {
        throw CocoaError(.coderInvalidValue)
      }
      return payload
    }
    FileRepresentation(exportedContentType: .folder) { try await $0.localFile() }
      .suggestedFileName { $0.name }
      .exportingCondition { !$0.url.isFileURL && $0.isDirectory }
    FileRepresentation(exportedContentType: .data) { try await $0.localFile() }
      .suggestedFileName { $0.name }
      .exportingCondition { !$0.url.isFileURL && !$0.isDirectory }
  }

  private func localFile() async throws -> SentTransferredFile {
    SentTransferredFile(try await promised.localFile(for: url))
  }
}

extension PaneModel {
  /// Called once, when a drag starts; in the listing's order.
  func draggedFiles(_ ids: [FileItem.ID]) -> [DraggedFile] {
    let wanted = Set(ids)
    let promised = PromisedDrag(model: self)
    return items.filter { wanted.contains($0.id) }.map { item in
      if !item.url.isFileURL { promised.add(item.url) }
      return DraggedFile(
        id: item.id, url: item.url, name: item.name, isDirectory: item.isDirectory,
        promised: promised)
    }
  }
}
