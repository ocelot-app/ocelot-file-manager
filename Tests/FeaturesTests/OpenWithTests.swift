import XCTest

/// Open With against an in-memory default-app store: no test
/// changes this Mac's Launch Services settings.
@MainActor
final class OpenWithTests: XCTestCase {
  var harness: PaneHarness!
  let preview = URL(fileURLWithPath: "/System/Applications/Preview.app")
  let other = URL(fileURLWithPath: "/Applications/Other.app")

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testUseForAllIsOneUndoStepThatBringsBackThePreviousApp() async throws {
    let file = try harness.file("report.pdf")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: file.path))
    harness.defaultApps.preset(preview, forType: "com.adobe.pdf")
    pane.changeAll(like: item, to: other)
    let registered = await waitUntil { self.harness.undo.canUndo }
    XCTAssertTrue(registered)
    XCTAssertEqual(harness.defaultApps.current(forType: "com.adobe.pdf"), other)
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "Change All"))"))
    await harness.undo.undo()
    XCTAssertEqual(
      harness.defaultApps.current(forType: "com.adobe.pdf"), preview, "the previous app is back")
    await harness.undo.redo()
    XCTAssertEqual(harness.defaultApps.current(forType: "com.adobe.pdf"), other)
  }

  func testChangeAllChangesTheTypeAndASecondPickOfTheSameAppIsNoStep() async throws {
    let file = try harness.file("report.pdf")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: file.path))
    let scope = try XCTUnwrap(PaneModel.typeScope(for: item))
    XCTAssertEqual(scope.identifier, "com.adobe.pdf")
    XCTAssertNil(scope.alsoCovers)
    harness.defaultApps.preset(preview, forType: "com.adobe.pdf")
    pane.changeAll(like: item, to: other)
    let changed = await waitUntil {
      self.harness.defaultApps.current(forType: "com.adobe.pdf") == self.other
    }
    XCTAssertTrue(changed)
    _ = await waitUntil { !pane.isMutating }
    pane.changeAll(like: item, to: other)  // already the default
    _ = await waitUntil { !pane.isMutating }
    try await Task.sleep(for: .milliseconds(100))
    await harness.undo.undo()
    XCTAssertEqual(
      harness.defaultApps.current(forType: "com.adobe.pdf"), preview, "one step: back to Preview")
    XCTAssertFalse(harness.undo.canUndo)
  }

  func testSayingNoChangesNothingAndShowsNoError() async throws {
    let file = try harness.file("photo.jpg")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: file.path))
    harness.defaultApps.refuse(with: .declined)
    pane.changeAll(like: item, to: other)
    let finished = await waitUntil { !pane.isMutating && self.harness.defaultApps.setCount == 0 }
    XCTAssertTrue(finished)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertNil(pane.alertMessage, "the user's no is not an error")
    XCTAssertFalse(harness.undo.canUndo)
    harness.defaultApps.refuse(with: .failed("nope"))
    pane.changeAll(like: item, to: other)
    let reported = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(reported, "a real failure is reported")
  }

  func testATypeScriptFileWarnsThatChangeAllCoversVideosToo() throws {
    let typescript = FileItem(
      url: harness.root.appendingPathComponent("app.ts"), isDirectory: false,
      contentTypeIdentifier: ContentSniffer.typeScriptIdentifier)
    let scope = try XCTUnwrap(PaneModel.typeScope(for: typescript))
    XCTAssertEqual(
      scope.identifier, "public.mpeg-2-transport-stream",
      "the type Launch Services uses for every .ts")
    XCTAssertNotNil(scope.alsoCovers)
    XCTAssertNotEqual(
      PaneModel.changeAllTitle(for: typescript),
      String(localized: "Use for All \(String(localized: ".ts files"))"))
    let pdf = FileItem(
      url: harness.root.appendingPathComponent("a.pdf"), isDirectory: false,
      contentTypeIdentifier: "com.adobe.pdf")
    XCTAssertEqual(
      PaneModel.changeAllTitle(for: pdf),
      String(localized: "Use for All \(String(localized: ".pdf files"))"))
  }

  func testOnlyRegularFilesOnDiskGetTheChoice() async throws {
    let file = try harness.file("a.txt")
    let folder = try harness.dir("Folder")
    let package = try harness.dir("Tool.app")
    try harness.file("Info.plist", in: try harness.dir("Contents", in: package))
    try FileManager.default.createSymbolicLink(
      at: harness.root.appendingPathComponent("FolderLink"), withDestinationURL: folder)
    let pane = await harness.pane()
    XCTAssertTrue(pane.canChooseApp(for: try XCTUnwrap(pane.item(withID: file.path))))
    XCTAssertFalse(
      pane.canChooseApp(for: try XCTUnwrap(pane.item(withID: folder.path))),
      "folders: Settings ▸ Default file manager")
    XCTAssertFalse(
      pane.canChooseApp(for: try XCTUnwrap(pane.items.first { $0.name == "FolderLink" })))
    if let app = pane.items.first(where: { $0.name == "Tool.app" }), app.isPackage {
      XCTAssertFalse(pane.canChooseApp(for: app), "packages are apps or documents of their own")
    }
  }

  func testTheAppListPutsTheDefaultFirstOnce() {
    let a = URL(fileURLWithPath: "/Applications/A.app")
    let b = URL(fileURLWithPath: "/Applications/B.app")
    XCTAssertEqual(WorkspaceService.ordered(defaultApp: b, candidates: [a, b, a]), [b, a])
    XCTAssertEqual(WorkspaceService.ordered(defaultApp: nil, candidates: [a, b]), [a, b])
  }

  func testOtherIsACommandForFilesOnly() async throws {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let folder = try harness.dir("Folder")
    let file = try harness.file("a.txt")
    let pane = await harness.pane()
    pane.selection = [folder.path]
    XCTAssertFalse(registry.isEnabled(.openWithOther, pane: pane))
    pane.selection = [file.path]
    XCTAssertTrue(registry.isEnabled(.openWithOther, pane: pane))
  }
}
