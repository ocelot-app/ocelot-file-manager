import XCTest

/// Settings a pane starts from come from the harness's throw-away domain, the
/// one its hosted views read, and a toggle writes back there: never the test
/// runner's standard domain, which every parallel test process shares.
@MainActor
final class AppSettingsTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  func testAPaneStartsFromTheHarnessDomainAndTogglesWriteBackThere() async throws {
    harness.settings.set(true, forKey: "showHiddenByDefault")
    harness.settings.set(false, forKey: "foldersFirst")
    let folder = try harness.dir("folder")
    try harness.file(".secret", in: folder)
    let pane = await harness.pane(at: folder)
    XCTAssertTrue(pane.includeHidden, "the domain's value, not the runner's default")
    XCTAssertEqual(pane.items.map(\.name), [".secret"])
    XCTAssertFalse(pane.sortSpec.dirsFirst)

    pane.toggleFoldersFirst()
    XCTAssertEqual(
      harness.settings.object(forKey: "foldersFirst") as? Bool, true,
      "the toggle persists into the same domain")
    XCTAssertTrue(AppSettings.foldersFirst)
  }
}
