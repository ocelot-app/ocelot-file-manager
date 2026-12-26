import XCTest

/// A pane showing one folder with a decoy selected, and a folder elsewhere
/// that a sidebar row stands for. Holds no tests itself.
@MainActor
class TreeCommandTestCase: XCTestCase {
  var harness: PaneHarness!
  var home: URL!
  var shown: URL!
  var decoy: URL!
  var place: URL!
  var folder: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    home = try harness.dir("home")
    EssentialFolders.testHome = home
    shown = try harness.dir("shown")
    decoy = try harness.file("decoy.txt", in: shown)
    place = try harness.dir("place")
    folder = try harness.dir("Work", in: place)
    try harness.file("inside.txt", in: folder)
  }

  override func tearDown() async throws {
    EssentialFolders.testHome = nil
    harness.tearDown()
  }

  // MARK: Fixtures

  func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  func names(in url: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
  }

  func subject(_ url: URL, role: TreeSubject.Role = .item) throws -> TreeSubject {
    let values = try url.resourceValues(forKeys: Set(DirectoryLoader.resourceKeys))
    let item = DirectoryLoader.item(url, values: values)
    return TreeSubject(item: item, entry: PaneModel.enterURL(for: item), role: role)
  }

  func paneWithDecoy(asksBeforeTrash: Bool = false) async -> PaneModel {
    let pane = await harness.pane(at: shown)
    pane.asksBeforeTrash = { asksBeforeTrash }
    pane.selection = [decoy.path]
    return pane
  }

  func assertDecoyUntouched(
    _ pane: PaneModel, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(exists(decoy), "the pane's selected item stays", file: file, line: line)
    XCTAssertEqual(pane.selection, [decoy.path], file: file, line: line)
    XCTAssertEqual(pane.currentURL.path, shown.path, file: file, line: line)
  }

  /// Waits for `condition`; running out of time fails the test.
  func expect(
    file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool
  ) async {
    let met = await waitUntil { condition() }
    XCTAssertTrue(met, "the expected state never came", file: file, line: line)
  }
}
