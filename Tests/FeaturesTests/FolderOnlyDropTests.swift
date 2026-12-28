import AppKit
import SwiftUI
import XCTest

/// The tab bar and the title of Favorites take folders and refuse files while
/// the pointer is still over them. The real views get a drag made up by the test.
@MainActor
final class FolderOnlyDropTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?
  private var board: NSPasteboard!
  private var systemBoard: NSPasteboard!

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

  // MARK: What is dragged

  func testTheDiskIsAskedOncePerDragAndNothingIsPromisedMeanwhile() async throws {
    let folder = try harness.dir("folder")
    let file = try harness.file("a.txt")
    let drag = FolderDrag()
    start([file, folder])
    XCTAssertEqual(drag.content(of: board), .pending)
    let known = await waitUntil { Self.names(drag.content(of: self.board)) == ["folder"] }
    XCTAssertTrue(known, "the file beside the folder is left out")
    start([file])
    XCTAssertEqual(drag.content(of: board), .pending, "a new drag asks again")
    let refused = await waitUntil { drag.content(of: self.board) == .folders([]) }
    XCTAssertTrue(refused)
  }

  func testTheAnswerForADragThatIsOverIsDropped() async throws {
    let slow = try harness.dir("slow")
    let gate = DispatchSemaphore(value: 0)
    let drag = FolderDrag { urls in
      if urls.contains(where: { $0.lastPathComponent == "slow" }) { gate.wait() }
      return urls
    }
    start([slow])
    XCTAssertEqual(drag.content(of: board), .pending)
    start([try XCTUnwrap(URL(string: "davs://host/folder/"))])
    XCTAssertEqual(drag.content(of: board), .folders([]), "nothing of a server opens here")
    gate.signal()
    try await Task.sleep(for: .milliseconds(200))  // proving that the late answer changes nothing
    XCTAssertEqual(drag.content(of: board), .folders([]))
  }

  func testATabIsToldFromTextAndFiles() throws {
    let id = UUID()
    board.clearContents()
    board.setString(DragDrop.tabStringPrefix + id.uuidString, forType: .string)
    XCTAssertTrue(DragDrop.carriesTab(board), "the id travels as a string too")
    board.clearContents()
    board.setData(Data(id.uuidString.utf8), forType: .init(DragDrop.tabType.identifier))
    XCTAssertTrue(DragDrop.carriesTab(board))
    XCTAssertEqual(FolderDrag().content(of: board), .tab)
    board.clearContents()
    board.setString("some text", forType: .string)
    XCTAssertFalse(DragDrop.carriesTab(board))
    XCTAssertEqual(FolderDrag().content(of: board), .folders([]))
  }

  // MARK: The views

  func testTheTabBarOpensFoldersAndRefusesFiles() async throws {
    let folder = try harness.dir("folder")
    let file = try harness.file("a.txt")
    let state = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    let host = host(TabBarView(window: state), size: NSSize(width: 500, height: 32))
    let first = state.tabs[0].id
    let onTab = NSPoint(x: 60, y: 16)
    let onPlus = NSPoint(x: 485, y: 16)

    for point in [onTab, onPlus] {
      start([file])
      XCTAssertFalse(try drop(at: point, in: host), "asked at once")
      try await Task.sleep(for: .milliseconds(200))  // the disk has answered by now
      XCTAssertFalse(try drop(at: point, in: host), "a file at \(point)")
      XCTAssertEqual(state.tabs.count, 1)
    }
    start([file, folder])
    var taken = await waitUntil { (try? self.drop(at: onTab, in: host)) == true }
    XCTAssertTrue(taken)
    XCTAssertEqual(state.tabs.count, 2)
    XCTAssertEqual(state.tabs[0].activePane.currentURL.lastPathComponent, "folder")
    XCTAssertEqual(state.tabs[1].id, first, "the folder opens before the tab it is dropped on")

    start([folder])
    taken = await waitUntil { (try? self.drop(at: onPlus, in: host)) == true }
    XCTAssertTrue(taken)
    XCTAssertEqual(state.tabs.count, 3)
    XCTAssertEqual(state.tabs[2].activePane.currentURL.lastPathComponent, "folder")
  }

  func testTheTabBarStillTakesATab() async throws {
    let state = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    state.newTab()
    let host = host(TabBarView(window: state), size: NSSize(width: 500, height: 32))
    board.clearContents()
    board.setData(
      Data(state.tabs[1].id.uuidString.utf8), forType: .init(DragDrop.tabType.identifier))
    XCTAssertEqual(try answer(at: NSPoint(x: 60, y: 16), in: host), .copy)
    XCTAssertEqual(try answer(at: NSPoint(x: 485, y: 16), in: host), .copy)
  }

  func testTheFavoritesTitleKeepsFoldersAndRefusesFiles() async throws {
    let folder = try harness.dir("folder")
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    let store = FavoritesStore(paths: [])
    let sidebar = SidebarModel(registry: harness.providers, favorites: store)
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let group = List {
      SidebarFavoritesGroup(
        pane: pane, sidebar: sidebar, isExpanded: .constant(true), importFromFinder: {},
        customize: {})
    }
    .environment(registry).environment(ProExtensions())
    let size = NSSize(width: 220, height: 200)
    let host = host(group, size: size)
    // Where the title is drawn is the list's business: every line is tried.
    let lines = stride(from: CGFloat(4), to: size.height, by: 8).map { NSPoint(x: 80, y: $0) }
    func dropSomewhere() -> Bool {
      lines.contains { (try? self.drop(at: $0, in: host)) == true }
    }

    start([file])
    _ = dropSomewhere()
    try await Task.sleep(for: .milliseconds(200))  // the disk has answered by now
    XCTAssertFalse(dropSomewhere(), "a file is refused")
    XCTAssertEqual(store.favorites.count, 0)

    start([file, folder])
    let taken = await waitUntil(.seconds(3)) { dropSomewhere() }
    XCTAssertTrue(taken)
    XCTAssertEqual(store.favorites.map(\.url.lastPathComponent), ["folder"])
  }

  // MARK: Helpers

  private static func names(_ content: FolderDrag.Content) -> [String]? {
    guard case .folders(let folders) = content else { return nil }
    return folders.map(\.lastPathComponent)
  }

  private func start(_ files: [URL]) {
    MadeUpDrag.start(files, on: board, allowing: DragDrop.ownOperations)
  }

  private func host(_ view: some View, size: NSSize) -> NSView {
    let host = NSHostingView(
      rootView: view.defaultAppStorage(harness.settings)
        .frame(width: size.width, height: size.height))
    window = hostOffScreen(host, size: size, styleMask: [.borderless])
    return host
  }

  private func answer(at point: NSPoint, in host: NSView) throws -> NSDragOperation {
    let drag = try madeUpDrag(at: point)
    for target in MadeUpDrag.targets(under: point, in: host) {
      _ = target.draggingEntered(drag)
      let answer = target.draggingUpdated(drag)
      target.draggingExited(drag)
      if answer != [] { return answer }
    }
    return []
  }

  /// One pass of the pointer that ends with the button let go.
  private func drop(at point: NSPoint, in host: NSView) throws -> Bool {
    let drag = try madeUpDrag(at: point)
    return MadeUpDrag.targets(under: point, in: host).contains { target in
      _ = target.draggingEntered(drag)
      guard target.draggingUpdated(drag) != [] else {
        target.draggingExited(drag)
        return false
      }
      return target.performDragOperation(drag)
    }
  }

  private func madeUpDrag(at point: NSPoint) throws -> MadeUpDrag {
    MadeUpDrag(
      window: try XCTUnwrap(window), pasteboard: board, location: point,
      mask: DragDrop.ownOperations)
  }
}
