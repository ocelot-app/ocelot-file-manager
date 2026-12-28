import AppKit
import XCTest

/// File ▸ New ▸, driven headlessly against a temp folder.
@MainActor
final class NewDocumentTests: XCTestCase {
  var harness: PaneHarness!
  var registry: CommandRegistry!
  var library: TemplateLibrary!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    library = TemplateLibrary(
      folder: harness.root.appendingPathComponent("Templates", isDirectory: true))
  }

  override func tearDown() {
    library.retire()
    harness.tearDown()
  }

  private func pane(at url: URL? = nil) async -> PaneModel {
    let pane = await harness.pane(at: url)
    pane.templates = library
    return pane
  }

  private func waitForRename(in pane: PaneModel, of name: String) async -> Bool {
    await waitUntil { pane.renamingID == harness.root.appendingPathComponent(name).path }
  }

  func testTheCommandCreatesSelectsAndStartsRenameOnTheBaseName() async throws {
    let pane = await pane()
    registry.perform(.newDocument(.docx), pane: pane)
    let name = DocumentKind.docx.defaultFileName
    let renaming = await waitForRename(in: pane, of: name)
    XCTAssertTrue(renaming, pane.alertMessage ?? "")
    XCTAssertEqual(pane.selection, [harness.root.appendingPathComponent(name).path])
    XCTAssertTrue(pane.items.contains { $0.name == name })

    pane.cancelRename()  // a rename in progress keeps file commands disabled
    registry.perform(.newDocument(.docx), pane: pane)
    let second = "\(String(localized: "Untitled")) 2.docx"
    let numbered = await waitForRename(in: pane, of: second)
    XCTAssertTrue(numbered)
    XCTAssertEqual(
      TextSelectionService.stemRange(of: second, isDirectory: false).length,
      "\(String(localized: "Untitled")) 2".utf16.count, "rename selects the name, not the extension"
    )
  }

  /// A new document nobody edited holds nothing to miss: Undo deletes it,
  /// with nothing to redo. Once edited, Undo moves it to the Trash and Redo
  /// brings it back.
  func testUndoDeletesAnUneditedDocumentAndTrashesAnEditedOne() async throws {
    let pane = await pane()
    let file = harness.root.appendingPathComponent(DocumentKind.text.defaultFileName)
    pane.createNewDocument(.text)
    var created = await waitForRename(in: pane, of: DocumentKind.text.defaultFileName)
    XCTAssertTrue(created)
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "New Document"))"))
    await harness.undo.undo()
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "deleted")
    XCTAssertFalse(harness.undo.canRedo, "nothing in the Trash to bring back")

    pane.cancelRename()
    pane.createNewDocument(.text)
    created = await waitForRename(in: pane, of: DocumentKind.text.defaultFileName)
    XCTAssertTrue(created)
    try Data("my notes".utf8).write(to: file)
    await harness.undo.undo()
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "undone into the Trash")
    await harness.undo.redo()  // restores it, so the Trash keeps nothing from this test
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  func testDisabledInAReadOnlyFolderAndInsideAnArchive() async throws {
    let locked = try harness.dir("ReadOnly")
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    }
    let readOnly = await pane(at: locked)
    XCTAssertFalse(registry.isEnabled(.newDocument(.text), pane: readOnly, selection: []))

    let writable = await pane()
    XCTAssertTrue(registry.isEnabled(.newDocument(.text), pane: writable, selection: []))

    let source = try harness.dir("src")
    try harness.file("a.txt", in: source)
    let zip = try harness.zip(source, as: "x.zip")
    let inside = await pane()
    inside.open([zip.path])
    let entered = await waitUntil { inside.isInsideArchive && !inside.isLoading }
    XCTAssertTrue(entered)
    XCTAssertFalse(registry.isEnabled(.newDocument(.docx), pane: inside, selection: []))
    inside.createNewDocument(.docx)  // even when called directly, the archive refuses
    let refused = await waitUntil { inside.alertMessage != nil }
    XCTAssertTrue(refused)
  }

  func testTemplatesAreListedAndCopiedWithKeepBoth() async throws {
    let folder = try await library.preparedFolder()
    let template = try harness.file("Memo.key", in: folder, bytes: 5)
    let listed = await waitUntil { self.library.templates.map(\.lastPathComponent) == ["Memo.key"] }
    XCTAssertTrue(listed, "the watcher notices a template added later: \(library.templates)")

    let pane = await pane()
    pane.createFromTemplate(template)
    let first = await waitForRename(in: pane, of: "Memo.key")
    XCTAssertTrue(first, pane.alertMessage ?? "")
    pane.cancelRename()
    pane.createFromTemplate(template)
    let second = await waitForRename(in: pane, of: "Memo 2.key")
    XCTAssertTrue(second, pane.alertMessage ?? "")
    XCTAssertEqual(try Data(contentsOf: harness.root.appendingPathComponent("Memo 2.key")).count, 5)
  }

  func testATemplateFolderIsCopiedWithEverythingInside() async throws {
    let folder = try await library.preparedFolder()
    let skeleton = try harness.dir("Project", in: folder)
    try harness.file("README.md", in: try harness.dir("docs", in: skeleton))
    let listed = await waitUntil { !self.library.templates.isEmpty }
    XCTAssertTrue(listed)

    let pane = await pane()
    pane.createFromTemplate(try XCTUnwrap(library.templates.first))
    let copied = await waitForRename(in: pane, of: "Project")
    XCTAssertTrue(copied, pane.alertMessage ?? "")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: harness.root.appendingPathComponent("Project/docs/README.md").path))
  }

  func testTheTemplateMenuIsCappedAndOpenTemplatesFolderCreatesIt() async throws {
    let pane = await pane()
    XCTAssertFalse(FileManager.default.fileExists(atPath: library.folder.path))
    registry.perform(.openTemplatesFolder, pane: pane)
    let opened = await waitUntil {
      pane.currentURL.standardizedFileURL == self.library.folder.standardizedFileURL
        && !pane.isLoading
    }
    XCTAssertTrue(opened, "created on first use and shown in the pane")

    for index in 0..<(DocumentTemplates.maxListedTemplates + 3) {
      try harness.file("t\(index).txt", in: library.folder)
    }
    // The watcher re-lists after each burst of changes; the newest listing wins.
    let capped = await waitUntil(watchEventDeadline) { self.library.isTruncated }
    XCTAssertTrue(capped)
    XCTAssertEqual(library.templates.count, DocumentTemplates.maxListedTemplates)
  }
}
