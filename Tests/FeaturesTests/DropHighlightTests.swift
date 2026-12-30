import AppKit
import SwiftUI
import XCTest

/// The highlight of a drop target goes when the drag is over, however it ends.
@MainActor
final class DropHighlightTests: XCTestCase {
  @Observable final class State { var targeted = false }

  /// The view of a mode as the pane shows it, inside the pane's drop target.
  private struct Host<Content: View>: View {
    let pane: PaneModel
    @Bindable var state: State
    @ViewBuilder let content: Content
    var body: some View {
      content.transferDrop(
        into: pane.listingDropDestination, pane: pane, targeted: $state.targeted)
    }
  }

  private var harness: PaneHarness!
  private var board: NSPasteboard!
  private var window: NSWindow?
  private var isButtonDown = false
  private let size = NSSize(width: 600, height: 500)

  override func setUpWithError() throws {
    harness = try PaneHarness()
    board = NSPasteboard(name: .init("OcelotDrag-\(UUID().uuidString)"))
    DragDrop.dragPasteboard = board
    DragDrop.isButtonDown = { [weak self] in self?.isButtonDown ?? false }
  }

  override func tearDown() {
    window?.close()
    window = nil
    DragDrop.dragPasteboard = NSPasteboard(name: .drag)
    DragDrop.isButtonDown = { NSEvent.pressedMouseButtons != 0 }
    board.releaseGlobally()
    harness.tearDown()
  }

  private func host(_ view: some View, for pane: PaneModel) async throws {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root =
      view
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: root), size: size, styleMask: [.titled])
  }

  /// Drags `file` over the middle of the window with the button held.
  private func dragOver(_ file: URL) async throws -> (NSView, MadeUpDrag) {
    let window = try XCTUnwrap(window)
    let content = try XCTUnwrap(window.contentView)
    let point = NSPoint(x: size.width / 2, y: size.height / 2)
    let appeared = await waitUntil { !MadeUpDrag.targets(under: point, in: content).isEmpty }
    XCTAssertTrue(appeared)
    MadeUpDrag.start([file], on: board, allowing: [.move, .copy])
    let target = try XCTUnwrap(MadeUpDrag.targets(under: point, in: content).last)
    let drag = MadeUpDrag(
      window: window, pasteboard: board, location: point, mask: [.move, .copy])
    isButtonDown = true
    _ = target.draggingEntered(drag)
    _ = target.draggingUpdated(drag)
    return (target, drag)
  }

  private func check(_ view: some View, _ mode: String, in pane: PaneModel, file: URL) async throws
  {
    let state = State()
    try await host(Host(pane: pane, state: state) { view }, for: pane)
    for drops in [true, false] {
      let (target, drag) = try await dragOver(file)
      try await Task.sleep(for: .milliseconds(200))  // proving that it stays while the drag goes on
      XCTAssertTrue(state.targeted, "\(mode): highlighted while the pointer rests")
      isButtonDown = false
      if drops {
        XCTAssertTrue(target.prepareForDragOperation(drag))
        XCTAssertTrue(target.performDragOperation(drag))
        target.concludeDragOperation(drag)
      }
      target.draggingEnded(drag)
      let ended = await waitUntil { !state.targeted }
      XCTAssertTrue(ended, "\(mode): drop \(drops)")
      try await Task.sleep(for: .milliseconds(200))  // proving that nothing lights it up again
      XCTAssertFalse(state.targeted, "\(mode): drop \(drops)")
    }
    window?.close()
  }

  func testTheFrameOfThePaneGoesInEveryModeThatHasOne() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    try await check(GalleryView(model: pane), "gallery", in: pane, file: file)
    try await check(FileGridView(model: pane), "icons", in: pane, file: file)
  }

  /// A folder's cell, a sidebar row and a path segment take files the same way.
  func testAFolderLosesItsHighlight() async throws {
    let file = try harness.file("a.txt")
    let folder = try harness.dir("Folder")
    let pane = await harness.pane(at: folder)
    try await check(Color.white, "folder", in: pane, file: file)
  }

  func testATabLosesItsHighlight() async throws {
    let folder = try harness.dir("Folder")
    let pane = await harness.pane()
    let state = State()
    let targeted = Binding(get: { state.targeted }, set: { state.targeted = $0 })
    let delegate = FolderOnlyDropDelegate(targeted: targeted) { _ in }
    try await host(TabTarget(state: state, delegate: delegate), for: pane)
    let (target, drag) = try await dragOver(folder)
    let lit = await waitUntil {
      _ = target.draggingUpdated(drag)  // the folder is looked at in the background
      return state.targeted
    }
    XCTAssertTrue(lit)
    isButtonDown = false
    XCTAssertTrue(target.performDragOperation(drag))
    target.draggingEnded(drag)
    let ended = await waitUntil { !state.targeted }
    XCTAssertTrue(ended)
  }

  private struct TabTarget: View {
    @Bindable var state: State
    let delegate: FolderOnlyDropDelegate
    var body: some View {
      Color.white.onDrop(
        of: FolderOnlyDropDelegate.types, delegate: delegate, highlight: $state.targeted)
    }
  }
}
