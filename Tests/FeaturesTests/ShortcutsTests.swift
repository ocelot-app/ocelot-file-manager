import AppIntents
import XCTest

/// Shortcuts actions against a recording app context.
@MainActor
final class ShortcutsTests: XCTestCase {
  private var opened: [URL] = []
  private var revealed: [URL] = []
  private var selection: [URL] = []

  override func setUp() {
    ShortcutsBridge.app = AppActions(
      open: { self.opened = $0 }, reveal: { self.revealed = $0 },
      selection: { self.selection })
  }
  override func tearDown() { ShortcutsBridge.app = nil }

  func testOpenAndRevealPassFilesOnDiskToTheApp() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
    let open = OpenFolderIntent()
    open.folder = IntentFile(fileURL: folder)
    _ = try await open.perform()
    XCTAssertEqual(opened, [folder.standardizedFileURL])

    let reveal = RevealItemsIntent()
    let file = folder.appendingPathComponent("a.txt")
    reveal.items = [
      IntentFile(fileURL: file), IntentFile(fileURL: file),
      IntentFile(data: Data(), filename: "memory.txt"),
    ]
    _ = try await reveal.perform()
    XCTAssertEqual(
      revealed, [file.standardizedFileURL], "duplicates once; data without a file is skipped")
  }

  func testNothingOnDiskOrAnAppStillStartingIsAnError() async throws {
    let reveal = RevealItemsIntent()
    reveal.items = [IntentFile(data: Data(), filename: "memory.txt")]
    do {
      _ = try await reveal.perform()
      XCTFail("nothing on disk")
    } catch ShortcutsError.notOnDisk {}
    ShortcutsBridge.app = nil
    let open = OpenFolderIntent()
    open.folder = IntentFile(fileURL: URL(fileURLWithPath: "/tmp"))
    do {
      _ = try await open.perform()
      XCTFail("not ready")
    } catch ShortcutsError.notReady {}
  }

  func testGetSelectionReturnsTheFrontmostSelectionAsFiles() async throws {
    selection = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b")]
    let result = try await GetSelectionIntent().perform()
    XCTAssertEqual(result.value?.compactMap(\.fileURL?.lastPathComponent), ["a.txt", "b"])
  }
}
