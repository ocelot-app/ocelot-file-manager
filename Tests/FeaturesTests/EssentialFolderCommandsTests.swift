import XCTest

/// A folder the system needs is refused at once: no Trash or Delete
/// Permanently question, no rename field, no cut, and the alert says why.
/// The home here is a stand-in inside the harness's folder.
@MainActor
final class EssentialFolderCommandsTests: XCTestCase {
  var harness: PaneHarness!
  var home: URL!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    home = try harness.dir("home")
    EssentialFolders.testHome = home
  }

  override func tearDown() {
    EssentialFolders.testHome = nil
    harness.tearDown()
  }

  private func paneSelecting(_ urls: [URL]) async -> PaneModel {
    let pane = await harness.pane(at: home)
    pane.asksBeforeTrash = { true }
    pane.selection = Set(urls.map(\.path))
    return pane
  }

  private func assertRefused(_ pane: PaneModel, file: StaticString = #filePath, line: UInt = #line)
  {
    let message = pane.alertMessage ?? ""
    XCTAssertTrue(message.contains("Documents"), message, file: file, line: line)
    pane.alertMessage = nil
  }

  func testTrashAndDeletePermanentlyRefuseWithoutAsking() async throws {
    let documents = try harness.dir("Documents", in: home)
    let notes = try harness.file("notes.txt", in: home)
    let pane = await paneSelecting([documents, notes])

    pane.requestTrash()
    XCTAssertNil(pane.pendingTrash, "no question")
    assertRefused(pane)
    pane.requestPermanentDelete()
    XCTAssertNil(pane.pendingPermanentDelete, "no question")
    assertRefused(pane)
    XCTAssertTrue(FileManager.default.fileExists(atPath: notes.path), "nothing else went either")
  }

  func testRenameAndBatchRenameRefuseWithoutAField() async throws {
    let documents = try harness.dir("Documents", in: home)
    let other = try harness.dir("Projects", in: home)
    let pane = await paneSelecting([documents])
    pane.renameSelection()
    XCTAssertNil(pane.renamingID)
    assertRefused(pane)

    pane.selection = [documents.path, other.path]
    pane.renameSelection()
    XCTAssertNil(pane.batchRename)
    assertRefused(pane)
  }

  func testCutRefusesAndLeavesTheClipboardAlone() async throws {
    let documents = try harness.dir("Documents", in: home)
    let pane = await paneSelecting([documents])
    pane.cutSelection()
    XCTAssertFalse(harness.clipboard.isCutActive)
    assertRefused(pane)
  }

  /// A slow second click on the name of a folder that can't be renamed is
  /// only a click: no field, no alert.
  func testASlowClickOnAnEssentialNameDoesNothing() async throws {
    let documents = try harness.dir("Documents", in: home)
    let pane = await paneSelecting([documents])
    pane.slowClickInterval = { 0.01 }
    let item = try XCTUnwrap(pane.item(withID: documents.path))
    pane.armSlowClickRename(of: item)
    try await Task.sleep(for: .milliseconds(100))  // proving nothing happens
    XCTAssertNil(pane.renamingID)
    XCTAssertNil(pane.alertMessage)
  }

  /// The Trash folder itself (shown with hidden files) gets no rename field
  /// and no Trash question either.
  func testTheTrashFolderRefusesWithoutAField() async throws {
    let trash = try harness.dir(".Trash", in: home)
    let pane = await harness.pane(at: home)
    pane.includeHidden = true
    _ = await waitUntil { pane.item(withID: trash.path) != nil }
    pane.asksBeforeTrash = { true }
    pane.selection = [trash.path]
    pane.renameSelection()
    XCTAssertNil(pane.renamingID)
    XCTAssertEqual(
      pane.alertMessage, "“.Trash” can’t be modified or deleted because it’s required by macOS.",
      "the same words as for Desktop")
    pane.alertMessage = nil
    pane.requestTrash()
    XCTAssertNil(pane.pendingTrash, "no question")
    XCTAssertNotNil(pane.alertMessage)
  }

  /// Ordinary items next to them still ask as before.
  func testOrdinaryItemsStillAsk() async throws {
    let notes = try harness.file("notes.txt", in: home)
    let pane = await paneSelecting([notes])
    pane.requestTrash()
    XCTAssertEqual(pane.pendingTrash?.map(\.id), [notes.path])
    XCTAssertNil(pane.alertMessage)
  }

  /// The check on a listing names nothing it should not.
  func testTheListingCheckJudgesByPathAlone() {
    let real = StandardLocations.home
    EssentialFolders.testHome = nil
    let refuses = { (path: String, isLink: Bool) in
      EssentialFolders.listedRefusal(of: [(URL(fileURLWithPath: path), isLink)]) != nil
    }
    XCTAssertTrue(refuses("/", false))
    XCTAssertTrue(refuses("/Volumes/Backup", false))
    XCTAssertTrue(refuses("/Applications", false))
    XCTAssertTrue(refuses("/Applications/Utilities", false))
    XCTAssertTrue(refuses("/private/var", false))
    XCTAssertTrue(refuses(real.path, false))
    XCTAssertTrue(refuses(real.appendingPathComponent("documents").path, false))
    XCTAssertTrue(refuses(real.appendingPathComponent("Applications").path, false))
    XCTAssertTrue(refuses(real.appendingPathComponent("Library/Keychains").path, false))
    XCTAssertTrue(refuses(real.appendingPathComponent("Library/Mobile Documents").path, false))
    XCTAssertFalse(refuses(real.appendingPathComponent("Library/SomeVendor").path, false))
    XCTAssertFalse(
      refuses(real.appendingPathComponent("Library/Application Support/OldApp").path, false))
    XCTAssertFalse(refuses("/tmp", true), "a link is only a link")
    XCTAssertFalse(refuses("/Applications/Calculator.app", false))
    XCTAssertFalse(refuses("/Applications/Utilities/Terminal.app", false))
    XCTAssertFalse(refuses(real.appendingPathComponent("Projects").path, false))
    XCTAssertFalse(refuses("/Volumes/Backup/Photos", false))
    XCTAssertTrue(refuses(real.appendingPathComponent(".Trash").path, false))
    XCTAssertTrue(refuses("/.Trashes", false))
    XCTAssertTrue(refuses("/Volumes/Backup/.Trashes/501", false))
    XCTAssertFalse(refuses(real.appendingPathComponent("Projects/.Trash").path, false))
    XCTAssertFalse(refuses("/Volumes/Backup/.Trashes/501/old.txt", false))
  }

  /// The data volume's spelling of a folder is the same folder.
  func testTheListingCheckSeesThroughTheDataVolumesPath() {
    EssentialFolders.testHome = nil
    let data = "/System/Volumes/Data" + StandardLocations.home.path
    let refuses = { (path: String) in
      EssentialFolders.listedRefusal(of: [(URL(fileURLWithPath: path), false)]) != nil
    }
    XCTAssertTrue(refuses(data))
    XCTAssertTrue(refuses(data + "/Documents"))
    XCTAssertTrue(refuses(data + "/Library/Keychains"))
    XCTAssertTrue(refuses("/System/Volumes/Data/Applications"))
    XCTAssertFalse(refuses(data + "/Projects"))
    XCTAssertFalse(refuses("/System/Volumes/Data/Users/Shared/Projects"))
  }
}
