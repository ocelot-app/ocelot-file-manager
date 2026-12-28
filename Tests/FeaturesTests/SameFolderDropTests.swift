import AppKit
import SwiftUI
import XCTest

/// Items let go in the folder they lie in: ⌥ asks for a copy and gets one
/// beside the original; without it the drop does nothing.
@MainActor
final class SameFolderDropTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?
  private var board: NSPasteboard!
  private var systemBoard: NSPasteboard!

  private static let option = InputSnapshot(isOptionDown: true)

  override func setUpWithError() throws {
    harness = try PaneHarness()
    board = NSPasteboard(name: .init("ocelot-test-\(UUID().uuidString)"))
    systemBoard = DragDrop.dragPasteboard
    DragDrop.dragPasteboard = board
  }

  override func tearDown() {
    DragDrop.dragPasteboard = systemBoard
    board.releaseGlobally()
    window?.close()
    window = nil
    harness.tearDown()
  }

  private func names(in folder: URL? = nil) -> [String] {
    let path = (folder ?? harness.root).path
    return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
  }

  func testOptionCopiesFilesAndFoldersBesideThemselvesInOneUndoStep() async throws {
    let file = try harness.file("a.txt")
    let folder = try harness.dir("folder")
    try harness.file("inner.txt", in: folder)
    let pane = await harness.pane()
    let dropped = DroppedItems(urls: [file, folder], isInternal: true)
    XCTAssertTrue(pane.handleDrop(dropped, into: pane.currentURL, keys: Self.option))
    let copied = await waitUntil {
      self.names() == ["a 2.txt", "a.txt", "folder", "folder 2"]
        && !self.harness.operations.isRunning
    }
    XCTAssertTrue(copied, "\(names())")
    XCTAssertEqual(names(in: harness.root.appendingPathComponent("folder 2")), ["inner.txt"])
    let undoable = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(undoable)
    await harness.undo.undo()
    XCTAssertEqual(names(), ["a.txt", "folder"])
    XCTAssertEqual(names(in: folder), ["inner.txt"], "the originals stay whole")
  }

  func testWithoutTheKeyNothingHappensAlsoForItemsOfAnotherApp() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    for isInternal in [true, false] {
      _ = pane.handleDrop(
        DroppedItems(urls: [file], isInternal: isInternal), into: pane.currentURL, keys: .plain)
    }
    try await Task.sleep(for: .milliseconds(300))  // proving that nothing is copied
    XCTAssertEqual(names(), ["a.txt"])
    XCTAssertFalse(harness.undo.canUndo)
  }

  func testAFolderLetGoOnItselfWithOptionIsRefused() async throws {
    let folder = try harness.dir("folder")
    let pane = await harness.pane()
    _ = pane.handleDrop(
      DroppedItems(urls: [folder], isInternal: true), into: folder, keys: Self.option)
    try await Task.sleep(for: .milliseconds(300))  // proving that nothing is copied
    XCTAssertEqual(names(), ["folder"])
    XCTAssertEqual(names(in: folder), [])
  }

  /// The real pane in each view gets the drag, as the window delivers it.
  func testEveryViewCopiesWithOption() async throws {
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.dropVolumes = DropVolumes { _, _ in true }
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let size = NSSize(width: 600, height: 400)
    let host = NSHostingView(
      rootView: PaneView(model: pane)
        .environment(registry).environment(ProExtensions())
        .defaultAppStorage(harness.settings)
        .frame(width: size.width, height: size.height))
    let window = hostOffScreen(host, size: size, styleMask: [.titled])
    self.window = window
    let point = NSPoint(x: 300, y: 80)  // below the rows, above the status bar
    let drag = MadeUpDrag(
      window: window, pasteboard: board, location: point, mask: DragDrop.ownOperations)

    func drop() -> Bool {
      MadeUpDrag.targets(under: point, in: host).contains { target in
        _ = target.draggingEntered(drag)
        guard target.draggingUpdated(drag) == .copy else {
          target.draggingExited(drag)
          return false
        }
        return target.performDragOperation(drag)
      }
    }
    var expected = ["a.txt"]
    for (index, mode) in [ViewMode.list, .gridMedium, .gallery].enumerated() {
      pane.viewMode = mode
      pane.input = { Self.option }
      MadeUpDrag.start([file], on: board, allowing: DragDrop.ownOperations)
      let taken = await waitUntil(.seconds(3)) { drop() }
      XCTAssertTrue(taken, "\(mode)")
      expected.append("a \(index + 2).txt")
      let copied = await waitUntil {
        self.names() == expected.sorted() && !self.harness.operations.isRunning
      }
      XCTAssertTrue(copied, "\(mode): \(names())")
    }
  }
}
