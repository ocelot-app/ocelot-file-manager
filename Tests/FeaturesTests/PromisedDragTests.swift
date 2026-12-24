import AppKit
import SwiftUI
import XCTest

/// Items that are not files on disk, dragged out of the list into another
/// app: read back through the pasteboard as the receiving app reads them.
@MainActor
final class PromisedDragTests: XCTestCase {
  var harness: PaneHarness!
  var zip: URL!
  var target: URL!
  var window: NSWindow?
  var board: NSPasteboard!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    let src = try harness.dir("src")
    try harness.file("a.txt", in: src, bytes: 5)
    try harness.file("deep.txt", in: try harness.dir("sub", in: src), bytes: 3)
    zip = try harness.zip(src, as: "x.zip")
    target = try harness.dir("target")
    board = NSPasteboard(name: .init("ocelot-test-\(UUID().uuidString)"))
  }

  override func tearDown() {
    board.releaseGlobally()
    window?.close()
    window = nil
    harness.tearDown()
  }

  private func paneInsideZip() async -> PaneModel {
    let pane = await harness.pane()
    pane.open([zip.path])
    _ = await waitUntil {
      pane.isInsideArchive && !pane.isLoading && pane.items.contains { $0.name == "a.txt" }
    }
    return pane
  }

  /// Puts the named rows on the pasteboard the way the table starts a drag.
  @discardableResult
  private func drag(_ names: [String], from pane: PaneModel) async throws -> [NSPasteboardWriting] {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root = FileTableView(model: pane, registry: registry)
      .environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: 600, height: 400)
    let hosted = NSHostingView(rootView: root)
    window = hostOffScreen(hosted, size: NSSize(width: 600, height: 400), styleMask: [.titled])
    let shown = await waitUntil { self.table(in: hosted)?.numberOfRows == pane.items.count }
    XCTAssertTrue(shown)
    let table = try XCTUnwrap(table(in: hosted))
    let writers = try names.map { name in
      let row = try XCTUnwrap(pane.items.firstIndex { $0.name == name })
      return try XCTUnwrap(table.dataSource?.tableView?(table, pasteboardWriterForRow: row))
    }
    board.clearContents()
    XCTAssertTrue(board.writeObjects(writers))
    return writers
  }

  private func table(in view: NSView) -> FileNSTableView? {
    if let table = view as? FileNSTableView { return table }
    return view.subviews.lazy.compactMap { self.table(in: $0) }.first
  }

  /// The app's side of the exchange, called as AppKit calls it when the
  /// receiving app asks for the files. The exchange itself needs a drag made
  /// with the mouse: without one AppKit never asks. The errors it was given.
  private func receive(_ writers: [NSPasteboardWriting]) async throws -> [Error] {
    var errors: [Error] = []
    for writer in writers {
      let promise = try XCTUnwrap(writer as? NSFilePromiseProvider)
      let delegate = try XCTUnwrap(promise.delegate)
      let name = delegate.filePromiseProvider(promise, fileNameForType: promise.fileType)
      let url = target.appendingPathComponent(name)
      let error = await withCheckedContinuation { continuation in
        delegate.filePromiseProvider(promise, writePromiseTo: url) {
          continuation.resume(returning: $0)
        }
      }
      if let error { errors.append(error) }
    }
    return errors
  }

  func testFilesAndFoldersOutOfAnArchiveReachAnotherApp() async throws {
    let pane = await paneInsideZip()
    let writers = try await drag(["a.txt", "sub"], from: pane)
    XCTAssertTrue(
      board.canReadObject(forClasses: [NSFilePromiseReceiver.self]), "another app sees files")
    let errors = try await receive(writers)
    XCTAssertTrue(errors.isEmpty, "\(errors)")
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a.txt")).count, 5)
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("sub/deep.txt")).count, 3)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: target.path).sorted(), ["a.txt", "sub"],
      "no staging name is left")
    XCTAssertNil(pane.alertMessage)
  }

  func testOcelotsOwnTargetsStillReadTheEntries() async throws {
    let pane = await paneInsideZip()
    try await drag(["a.txt", "sub"], from: pane)
    let urls = try XCTUnwrap(DragDrop.ownURLs(on: board))
    XCTAssertEqual(urls.map { ArchiveURL.name(of: $0) }, ["a.txt", "sub"])
  }

  func testAFailedExtractionIsReportedAndLeavesNothing() async throws {
    let pane = await paneInsideZip()
    let writers = try await drag(["a.txt", "sub"], from: pane)
    try Data(try Data(contentsOf: zip).prefix(60)).write(to: zip)  // damaged after the drag began
    let errors = try await receive(writers)
    XCTAssertEqual(errors.count, 2, "the receiving app is told for each item")
    XCTAssertTrue(pane.alertMessage?.hasPrefix("Drop failed") == true, pane.alertMessage ?? "")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
  }

  func testTheWholeDragIsExtractedAtTheFirstRequest() async throws {
    let pane = await paneInsideZip()
    let writers = try await drag(["a.txt", "sub"], from: pane)
    let first = try await receive([writers[0]])
    try Data().write(to: zip)  // a second extraction would fail
    let second = try await receive([writers[1]])
    XCTAssertTrue(first.isEmpty && second.isEmpty, "\(first + second)")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: target.appendingPathComponent("sub/deep.txt").path))
  }

  func testAProtectedArchiveAsksForItsPasswordAndTheNextDragWorks() async throws {
    zip = try harness.zip(
      harness.root.appendingPathComponent("src"), as: "locked.zip", password: "pw")
    let pane = await paneInsideZip()
    let refused = try await receive(try await drag(["a.txt"], from: pane))
    XCTAssertEqual(refused.count, 1, "the other app is not kept waiting for the answer")
    XCTAssertNil(pane.alertMessage, "the prompt says it already")
    pane.submitPassword("pw", for: try XCTUnwrap(pane.passwordPrompt))

    let entry = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })
    let errors = try await receive([PromisedDrag(model: pane).promise(entry)])
    XCTAssertTrue(errors.isEmpty, "\(errors)")
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a.txt")).count, 5)
  }

  func testAnItemAtTheTargetIsNeverWrittenOver() async throws {
    let pane = await paneInsideZip()
    let entry = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })
    let taken = try harness.file("a.txt", in: target, bytes: 9)
    let drag = PromisedDrag(model: pane)
    _ = drag.promise(entry)
    do {
      try await drag.deliver(entry.url, to: taken)
      XCTFail("must refuse")
    } catch {}
    XCTAssertEqual(try Data(contentsOf: taken).count, 9)
    XCTAssertNotNil(pane.alertMessage)
  }

  // MARK: Icon view and gallery (DraggedFile)

  func testEverySelectedItemIsDraggedOnItsOwnInTheListingsOrder() async throws {
    try harness.file("b.txt")
    try harness.file("c.txt")
    let pane = await harness.pane()
    let ids = pane.items.filter { !$0.isDirectory }.map(\.id)
    XCTAssertGreaterThan(ids.count, 2)
    XCTAssertEqual(pane.draggedFiles(ids.reversed() + ["/gone"]).map(\.id), ids)
  }

  func testAFileOnDiskOffersItsURLAndAnEntryAFileMadeOnDrop() async throws {
    let disk = await harness.pane()
    let file = try XCTUnwrap(disk.draggedFiles([zip.path]).first)
    let onDisk = NSItemProvider()
    onDisk.register(file)
    XCTAssertTrue(onDisk.hasItemConformingToTypeIdentifier("public.file-url"))
    let own = await DragDrop.extract(from: [onDisk])
    XCTAssertEqual(own.urls.map(\.path), [zip.path])

    let pane = await paneInsideZip()
    let entries = pane.draggedFiles(pane.items.map(\.id))
    XCTAssertEqual(entries.map(\.name), ["sub", "a.txt"])
    for entry in entries {
      let provider = NSItemProvider()
      provider.register(entry)
      XCTAssertFalse(provider.hasItemConformingToTypeIdentifier("public.file-url"))
      let type = entry.isDirectory ? "public.folder" : "public.data"
      XCTAssertTrue(provider.registeredTypeIdentifiers.contains(type))
      let local = try await entry.promised.localFile(for: entry.url)
      XCTAssertEqual(local.lastPathComponent, entry.name)
      XCTAssertTrue(FileManager.default.fileExists(atPath: local.path))
    }
  }

  func testPromisedTypesAreOnesAppKitTakes() {
    func type(_ name: String, folder: Bool) -> String {
      PromisedItem.type(
        of: FileItem(
          url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, isDirectory: folder,
          isHidden: false, size: nil, modified: nil, contentTypeIdentifier: nil)
      ).identifier
    }
    XCTAssertEqual(type("a.txt", folder: false), "public.plain-text")
    XCTAssertEqual(type("Tool.app", folder: true), "com.apple.application-bundle")
    XCTAssertEqual(type("v1.2", folder: true), "public.folder")
    XCTAssertEqual(type("README", folder: false), "public.data")
  }
}
