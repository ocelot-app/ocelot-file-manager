import XCTest

/// The "Allow AI assistants" switch in Settings: what it shows, what it
/// saves, and the guide link beside it.
@MainActor
final class AIAssistantAccessTests: XCTestCase {
  var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  func testTheSwitchLoadsAndSavesThroughTheStore() async {
    let access = AIAssistantAccess(store: AutomationAccessStore(dataFolder: folder))
    await access.load()
    XCTAssertFalse(access.isAllowed)
    access.setAllowed(true)
    XCTAssertTrue(access.isAllowed, "shown at once")
    await access.pendingSave?.value
    XCTAssertNil(access.saveError)
    let saved = await AutomationAccessStore(dataFolder: folder).isAllowed()
    XCTAssertTrue(saved)
  }

  func testAFailedSaveTurnsTheSwitchBackAndSaysWhy() async throws {
    try Data().write(to: folder)  // a file where the data folder should be
    let access = AIAssistantAccess(store: AutomationAccessStore(dataFolder: folder))
    access.setAllowed(true)
    await access.pendingSave?.value
    XCTAssertFalse(access.isAllowed)
    XCTAssertNotNil(access.saveError)
  }

  func testALoadAnsweringAfterTheUsersChangeDoesNotUndoIt() async {
    let access = AIAssistantAccess(store: AutomationAccessStore(dataFolder: folder))
    let loading = Task { await access.load() }
    access.setAllowed(true)
    await loading.value
    await access.pendingSave?.value
    XCTAssertTrue(access.isAllowed)
  }

  /// The ⓘ beside the switch opens the guide's AI assistants section: the
  /// page and its heading must exist under those names.
  func testTheGuideLinkPointsAtAnExistingSection() throws {
    let url = try XCTUnwrap(AIAssistantSettingsRow.guide)
    XCTAssertEqual(
      url.absoluteString, "https://getocelot.app/docs/automation.html#ai-assistants-mcp")
    let guide = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/user/automation.md")
    let text = try String(contentsOf: guide, encoding: .utf8)
    XCTAssertTrue(text.contains("\n## AI assistants (MCP)\n"), "the heading the anchor comes from")
  }
}
