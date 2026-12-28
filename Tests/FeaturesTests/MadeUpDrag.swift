import AppKit

/// What a target is told about a drag; the operations are the test's to choose.
final class MadeUpDrag: NSObject, NSDraggingInfo {
  let draggingDestinationWindow: NSWindow?
  let draggingPasteboard: NSPasteboard
  let draggingLocation: NSPoint
  let draggingSourceOperationMask: NSDragOperation

  init(window: NSWindow, pasteboard: NSPasteboard, location: NSPoint, mask: NSDragOperation) {
    draggingDestinationWindow = window
    draggingPasteboard = pasteboard
    draggingLocation = location
    draggingSourceOperationMask = mask
  }

  /// Puts `files` on `board` as a drag inside Ocelot does, one entry for each.
  static func start(
    _ files: [URL], on board: NSPasteboard, allowing operations: NSDragOperation
  ) {
    let items = files.map { file in
      let item = NSPasteboardItem()
      item.setString(file.absoluteString, forType: .fileURL)
      if let payload = DragDrop.encodeInternal([file], allowing: operations) {
        item.setData(payload, forType: .init(DragDrop.pathsType.identifier))
      }
      return item
    }
    board.clearContents()
    board.writeObjects(items)
  }

  /// The views under `point` (in the window) that take drags, the front one first.
  static func targets(under point: NSPoint, in view: NSView) -> [NSView] {
    guard view.bounds.contains(view.convert(point, from: nil)) else { return [] }
    let inside = view.subviews.reversed().flatMap { targets(under: point, in: $0) }
    return view.registeredDraggedTypes.isEmpty ? inside : inside + [view]
  }

  var draggedImageLocation: NSPoint { draggingLocation }
  var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { draggingPasteboard.changeCount }
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}
