import AppKit
import SwiftUI
import XCTest

/// What the pointer promises before a drop: nothing beside it for a move, "+"
/// for a copy, an arrow for an alias, a refusal where the drop would do nothing. The rule is tested alone, then through
/// the real views, which get a drag made up by the test.
@MainActor
final class DropEffectTests: XCTestCase {
  var harness: PaneHarness!
  var window: NSWindow?
  private var board: NSPasteboard!
  private var systemBoard: NSPasteboard!

  private static let option = InputSnapshot(isOptionDown: true)
  private static let alias = InputSnapshot(isCommandDown: true, isOptionDown: true)
  private static let entry = ArchiveURL.url(
    archiveFile: URL(fileURLWithPath: "/tmp/x.zip"), innerPath: "a.txt")
  private nonisolated static let everything: NSDragOperation = [.move, .copy, .link]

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

  // MARK: The rule

  func testTheEffectFollowsTheDiskAndTheKeys() {
    let file = URL(fileURLWithPath: "/tmp/a.txt")
    let folder = URL(fileURLWithPath: "/tmp/folder", isDirectory: true)
    func effect(
      _ origin: DragDrop.Origin, keys: InputSnapshot = .plain, sameVolume: Bool? = true
    ) -> DragDrop.Effect {
      DragDrop.effect(of: origin, into: folder, keys: keys, sameVolume: sameVolume)
    }
    let own = DragDrop.Origin.ownFiles(first: file)
    XCTAssertEqual(effect(own), .move)
    XCTAssertEqual(effect(own, sameVolume: nil), .move, "until the disk has answered")
    XCTAssertEqual(effect(own, sameVolume: false), .copy, "another disk")
    XCTAssertEqual(effect(own, keys: Self.option), .copy)
    XCTAssertEqual(effect(own, keys: Self.alias), .alias)
    XCTAssertEqual(effect(own, keys: Self.alias, sameVolume: false), .alias)
    XCTAssertEqual(effect(.ownArchive), .copy, "the archive keeps its entry")
    XCTAssertEqual(effect(.ownArchive, keys: Self.option), .copy)
    XCTAssertEqual(effect(.ownArchive, keys: Self.alias), .refused, "no original on a disk")
    XCTAssertEqual(effect(.ownServer), .copy)
    XCTAssertEqual(effect(.ownServer, keys: Self.option), .copy)
    XCTAssertEqual(effect(.ownServer, keys: Self.alias), .refused)
    XCTAssertEqual(effect(.ownPlace), .refused, "a computer of the network is no file")
    XCTAssertEqual(effect(.otherApp), .copy)
    XCTAssertEqual(effect(.otherApp, keys: Self.alias), .alias)
  }

  func testADropOnAServerAlwaysCopies() throws {
    let server = try XCTUnwrap(URL(string: "sftp://host/folder/"))
    let own = DragDrop.Origin.ownFiles(first: URL(fileURLWithPath: "/tmp/a.txt"))
    for keys in [.plain, Self.option, Self.alias] {
      XCTAssertEqual(
        DragDrop.effect(of: own, into: server, keys: keys, sameVolume: nil), .copy)
      XCTAssertEqual(
        DragDrop.effect(of: .ownArchive, into: server, keys: keys, sameVolume: nil), .copy)
      XCTAssertEqual(
        DragDrop.effect(of: .ownServer, into: server, keys: keys, sameVolume: nil), .refused,
        "a drop does not copy from server to server")
    }
  }

  func testNothingIsPromisedInsideAnArchive() {
    let file = URL(fileURLWithPath: "/tmp/a.txt")
    let inside = ArchiveURL.root(of: URL(fileURLWithPath: "/tmp/x.zip"))
    for origin in [DragDrop.Origin.ownFiles(first: file), .ownArchive, .ownServer, .otherApp] {
      XCTAssertEqual(
        DragDrop.effect(of: origin, into: inside, keys: .plain, sameVolume: nil), .refused)
    }
  }

  /// The pointer asks what the drop asks: a drop that would find no room is
  /// refused while it can still be taken elsewhere.
  func testNothingIsPromisedWhileATransferWithAServerWouldBeRefused() async throws {
    let pane = await harness.pane()
    let server = try XCTUnwrap(URL(string: "davs://host/folder/"))
    let mayEnd = TestGate()
    let job = Task { @MainActor in
      await harness.operations.runJob(title: "Busy", total: 1) { _ in await mayEnd.wait() }
    }
    let started = await waitUntil { self.harness.operations.isRunning }
    XCTAssertTrue(started)
    let file = try harness.file("a.txt")
    startDrag(of: file)
    XCTAssertEqual(pane.dropEffect(of: board, into: server), .refused, "an upload has no line")
    XCTAssertEqual(pane.dropEffect(of: board, into: pane.currentURL), .move, "this one waits")
    startDrag(of: server.appendingPathComponent("b.txt"))
    XCTAssertEqual(pane.dropEffect(of: board, into: pane.currentURL), .refused)
    mayEnd.release()
    _ = await job.value
    XCTAssertEqual(pane.dropEffect(of: board, into: pane.currentURL), .copy)
    startDrag(of: file)
    XCTAssertEqual(pane.dropEffect(of: board, into: server), .copy)
  }

  func testAnAppKitTargetAnswersOnlyWhatTheSourceAllows() {
    XCTAssertEqual(DragDrop.Effect.alias.operation(allowedBy: Self.everything), .link)
    XCTAssertEqual(DragDrop.Effect.alias.operation(allowedBy: .copy), .copy)
    XCTAssertEqual(DragDrop.Effect.move.operation(allowedBy: Self.everything), .move)
    XCTAssertEqual(DragDrop.Effect.move.operation(allowedBy: .copy), .copy)
    XCTAssertEqual(DragDrop.Effect.alias.operation(allowedBy: [.move, .copy]), .copy)
    XCTAssertEqual(DragDrop.Effect.copy.operation(allowedBy: .move), .move)
    XCTAssertEqual(DragDrop.Effect.refused.operation(allowedBy: Self.everything), [])
  }

  // MARK: The disk

  func testAFolderIsLookedAtOncePerDrag() async {
    let asked = Counter()
    let volumes = DropVolumes { _, _ in
      asked.increment()
      return false
    }
    let file = URL(fileURLWithPath: "/tmp/a.txt")
    let folder = URL(fileURLWithPath: "/tmp/folder")
    board.clearContents()
    let first = DropVolumes.Drag(board)
    XCTAssertNil(volumes.sameVolume(file, folder, drag: first), "never waits for the disk")
    XCTAssertNil(volumes.sameVolume(file, folder, drag: first))
    let answered = await waitUntil { volumes.sameVolume(file, folder, drag: first) == false }
    XCTAssertTrue(answered)
    XCTAssertEqual(asked.value, 1)

    board.clearContents()
    XCTAssertNil(
      volumes.sameVolume(file, folder, drag: DropVolumes.Drag(board)), "a new drag asks again")
  }

  func testADiskThatNeverAnswersCountsAsAnother() async {
    let hung = DispatchSemaphore(value: 0)
    defer { hung.signal() }
    let volumes = DropVolumes { _, _ in
      hung.wait()
      return true
    }
    board.clearContents()
    let drag = DropVolumes.Drag(board)
    let gaveUp = await waitUntil {
      volumes.sameVolume(
        URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b"), drag: drag) == false
    }
    XCTAssertTrue(gaveUp)
  }

  /// /dev, a volume of its own on every Mac, stands in for the other disk; it
  /// is only looked at.
  func testTheRealProbeTellsAnotherDisk() async throws {
    let file = try harness.file("a.txt")
    let folder = try harness.dir("folder")
    let pane = await harness.pane()
    startDrag(of: file)
    let dev = URL(fileURLWithPath: "/dev", isDirectory: true)
    let copies = await waitUntil { pane.dropEffect(of: self.board, into: dev) == .copy }
    XCTAssertTrue(copies)
    _ = pane.dropEffect(of: board, into: folder)
    try await Task.sleep(for: .milliseconds(200))  // proving it does NOT turn into a copy
    XCTAssertEqual(pane.dropEffect(of: board, into: folder), .move)
  }

  // MARK: The views

  func testTheListShowsIt() async throws {
    try await checkBadges { FileListView(model: $0) }
  }

  func testTheIconViewShowsIt() async throws {
    try await checkBadges { pane in
      FileGridView(model: pane).transferDrop(
        into: pane.currentURL, pane: pane, targeted: .constant(false))
    }
  }

  func testTheGalleryShowsIt() async throws {
    try await checkBadges { pane in
      GalleryView(model: pane).transferDrop(
        into: pane.currentURL, pane: pane, targeted: .constant(false))
    }
  }

  func testGroupedResultsShowIt() async throws {
    try await checkBadges { pane in
      GroupedResultsView(pane: pane).transferDrop(
        into: pane.currentURL, pane: pane, targeted: .constant(false))
    }
  }

  // MARK: Search results on screen

  func testTheListingTakesADropOnlyWhileItIsOneFolder() async throws {
    try harness.file("a.txt")
    let pane = await harness.pane()
    XCTAssertEqual(pane.listingDropDestination, pane.currentURL)
    pane.searchText = "a"
    XCTAssertNil(pane.listingDropDestination, "results lie in many folders")
    pane.searchText = "  "
    XCTAssertEqual(pane.listingDropDestination, pane.currentURL, "no search without text")
  }

  /// A result let go among the results stays in its own folder. The real
  /// pane is hosted in each view, and it gets a drag made up by the test.
  func testADropAmongSearchResultsIsRefusedInEveryView() async throws {
    let sub = try harness.dir("sub")
    let hit = try harness.file("hit.txt", in: sub)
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
    let point = NSPoint(x: 300, y: 150)  // below the rows, above the status bar
    let info = MadeUpDrag(window: window, pasteboard: board, location: point, mask: Self.everything)
    startDrag(of: hit)

    let views: [(name: String, mode: ViewMode, grouping: ResultGrouping)] = [
      ("list", .list, .none), ("icons", .gridMedium, .none), ("gallery", .gallery, .none),
      ("grouped results", .list, .folder),
    ]
    for view in views {
      pane.searchText = ""
      pane.viewMode = view.mode
      pane.resultGrouping = view.grouping
      let taken = await waitUntil(.seconds(3)) {
        self.hover(over: host, at: point, mask: Self.everything) == .move
      }
      XCTAssertTrue(taken, "\(view.name): the folder itself takes the drop")

      pane.searchText = "hit"
      let found = await waitUntil { pane.items.map(\.name) == ["hit.txt"] }
      XCTAssertTrue(found, view.name)
      let refused = await waitUntil(.seconds(3)) {
        self.hover(over: host, at: point, mask: Self.everything) == []
      }
      XCTAssertTrue(refused, "\(view.name): the results take no drop")
      for target in Self.targets(under: point, in: host) {
        _ = target.draggingEntered(info)
        XCTAssertFalse(target.performDragOperation(info), view.name)
      }
    }
    try await Task.sleep(for: .milliseconds(300))  // proving that nothing moves
    XCTAssertTrue(FileManager.default.fileExists(atPath: hit.path), "the result is in its folder")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: harness.root.path), ["sub"])
    XCTAssertFalse(harness.undo.canUndo)
  }

  /// The keys change while the pointer rests: the highlight goes with the
  /// refusal and comes back with the promise, and a refused drop does nothing.
  func testTheHighlightFollowsTheKeysAndARefusedDropMakesNothing() async throws {
    let folder = try harness.dir("folder")
    let pane = await harness.pane()
    var targeted = false
    let size = NSSize(width: 200, height: 100)
    let host = NSHostingView(
      rootView: Color.white.frame(width: size.width, height: size.height).transferDrop(
        into: folder, pane: pane, targeted: Binding(get: { targeted }, set: { targeted = $0 })))
    window = hostOffScreen(host, size: size, styleMask: [.titled])
    let middle = NSPoint(x: 100, y: 50)
    let target = try XCTUnwrap(Self.targets(under: middle, in: host).first)
    let window = try XCTUnwrap(window)
    let info = MadeUpDrag(
      window: window, pasteboard: board, location: middle, mask: Self.everything)

    startDrag(of: Self.entry)
    pane.input = { Self.alias }
    XCTAssertEqual(target.draggingEntered(info), [])
    XCTAssertFalse(targeted, "refused from the start")
    pane.input = { .plain }
    XCTAssertEqual(target.draggingUpdated(info), .copy)
    XCTAssertTrue(targeted)
    pane.input = { Self.alias }
    XCTAssertEqual(target.draggingUpdated(info), [])
    XCTAssertFalse(targeted)
    XCTAssertFalse(target.performDragOperation(info))
    try await Task.sleep(for: .milliseconds(200))  // proving that nothing happens
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    XCTAssertNil(pane.alertMessage)
  }

  /// SwiftUI's list allows its rows a move only; the table under it is told
  /// more, and still allows it after the results changed.
  func testRowsOfGroupedResultsAllowACopyAndAnAlias() async throws {
    try harness.file("a.txt")
    let pane = await harness.pane()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let size = NSSize(width: 400, height: 300)
    let host = NSHostingView(
      rootView: GroupedResultsView(pane: pane)
        .environment(registry).environment(ProExtensions())
        .defaultAppStorage(harness.settings)
        .frame(width: size.width, height: size.height))
    window = hostOffScreen(host, size: size, styleMask: [.titled])
    func allowed() -> NSDragOperation? {
      Self.table(in: host).map {
        $0.draggingSession(NSDraggingSession(), sourceOperationMaskFor: .withinApplication)
      }
    }
    var everything = await waitUntil { allowed() == DragDrop.ownOperations }
    XCTAssertTrue(everything)
    try harness.file("b.txt")
    await pane.reloadAndWait()
    everything = await waitUntil {
      (Self.table(in: host)?.numberOfRows ?? 0) >= 3 && allowed() == DragDrop.ownOperations
    }
    XCTAssertTrue(everything, "the header and both files, and the rows as free as before")
  }

  // MARK: Helpers

  private static func table(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.lazy.compactMap { table(in: $0) }.first
  }

  private func startDrag(of file: URL, allowing operations: NSDragOperation = everything) {
    let item = NSPasteboardItem()
    item.setString(file.absoluteString, forType: .fileURL)
    if let payload = DragDrop.encodeInternal([file], allowing: operations) {
      item.setData(payload, forType: .init(DragDrop.pathsType.identifier))
    }
    board.clearContents()
    board.writeObjects([item])
  }

  private func checkBadges<Content: View>(@ViewBuilder _ view: (PaneModel) -> Content) async throws
  {
    try harness.dir("folder")
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    let sameDisk = DiskAnswer(true)
    pane.dropVolumes = DropVolumes { _, _ in sameDisk.value }
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let size = NSSize(width: 600, height: 400)
    let root = view(pane)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    let host = NSHostingView(rootView: root)
    window = hostOffScreen(host, size: size, styleMask: [.titled])
    try await Task.sleep(for: .milliseconds(300))  // the lazy views lay their cells out

    func shown(_ expected: NSDragOperation, mask: NSDragOperation = Self.everything) async -> Bool {
      await waitUntil(.seconds(3)) {
        self.hover(over: host, at: NSPoint(x: 300, y: 60), mask: mask) == expected
      }
    }
    startDrag(of: file)
    var ok = await shown(.move)
    XCTAssertTrue(ok, "a move within the disk")
    pane.input = { Self.option }
    ok = await shown(.copy)
    XCTAssertTrue(ok, "⌥ copies")
    pane.input = { Self.alias }
    ok = await shown(.link)
    XCTAssertTrue(ok, "⌥⌘ makes an alias")
    startDrag(of: file, allowing: .copy)
    ok = await shown(.copy, mask: .copy)
    XCTAssertTrue(ok, "an alias from a source that allows a copy only is not refused")

    pane.input = { .plain }
    sameDisk.value = false
    startDrag(of: file)
    ok = await shown(.copy)
    XCTAssertTrue(ok, "another disk copies")

    let onServer = try XCTUnwrap(URL(string: "davs://host/a.txt"))
    for item in [Self.entry, onServer] {
      startDrag(of: item)
      pane.input = { .plain }
      ok = await shown(.copy)
      XCTAssertTrue(ok, "\(item) is copied out")
      pane.input = { Self.alias }
      XCTAssertEqual(
        hover(over: host, at: NSPoint(x: 300, y: 60), mask: Self.everything), [],
        "no alias to \(item)")
      pane.input = { .plain }
      ok = await shown(.copy)
      XCTAssertTrue(ok, "the keys are released: the same drag copies again")
    }
  }

  /// One move of the pointer with a drag, as the window delivers it.
  private func hover(over host: NSView, at point: NSPoint, mask: NSDragOperation)
    -> NSDragOperation
  {
    guard let window else { return [] }
    let info = MadeUpDrag(window: window, pasteboard: board, location: point, mask: mask)
    // SwiftUI's drop targets lie beside the content they cover, not above it.
    for candidate in Self.targets(under: point, in: host) {
      _ = candidate.draggingEntered(info)
      let answer = candidate.draggingUpdated(info)
      candidate.draggingExited(info)
      if answer != [] { return answer }
    }
    return []
  }

  /// The views under `point` (in the window) that take drags, the front one first.
  private static func targets(under point: NSPoint, in view: NSView) -> [NSView] {
    guard view.bounds.contains(view.convert(point, from: nil)) else { return [] }
    let inside = view.subviews.reversed().flatMap { targets(under: point, in: $0) }
    return view.registeredDraggedTypes.isEmpty ? inside : inside + [view]
  }
}

/// What a target is told about a drag; the operations are the test's to choose.
private final class MadeUpDrag: NSObject, NSDraggingInfo {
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

/// Read by a probe off the main thread, set by the test: guarded by the lock.
private final class DiskAnswer: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Bool
  init(_ value: Bool) { stored = value }
  var value: Bool {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

/// Counts calls made off the main thread: guarded by the lock.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}
