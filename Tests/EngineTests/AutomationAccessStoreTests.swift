import XCTest

/// Ocelot's own switch for AI assistants: off until turned on, and a
/// broken file never turns it on.
final class AutomationAccessStoreTests: XCTestCase {
  var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  private var file: URL { folder.appendingPathComponent(AutomationAccessStore.fileName) }

  func testOffUntilTurnedOnAndTheChoiceIsKept() async throws {
    let store = AutomationAccessStore(dataFolder: folder)
    let initially = await store.isAllowed()
    XCTAssertFalse(initially, "no file: off")
    try await store.setAllowed(true, generation: 1)
    let reopened = await AutomationAccessStore(dataFolder: folder).isAllowed()
    XCTAssertTrue(reopened, "read back from the file")
  }

  func testAnOlderChangeArrivingLateIsDropped() async throws {
    let store = AutomationAccessStore(dataFolder: folder)
    try await store.setAllowed(false, generation: 2)
    try await store.setAllowed(true, generation: 1)
    let allowed = await AutomationAccessStore(dataFolder: folder).isAllowed()
    XCTAssertFalse(allowed)
  }

  func testADamagedOrOversizedFileKeepsAssistantsOut() async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{\"allowed\":tru".utf8).write(to: file)
    let damaged = await AutomationAccessStore(dataFolder: folder).isAllowed()
    XCTAssertFalse(damaged)
    let padding = String(repeating: " ", count: AutomationAccessStore.maxBytes)
    try Data("{\"allowed\":true}\(padding)".utf8).write(to: file)
    let oversized = await AutomationAccessStore(dataFolder: folder).isAllowed()
    XCTAssertFalse(oversized)
  }

  func testAFolderInThePlaceOfTheFileKeepsAssistantsOut() async throws {
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    let allowed = await AutomationAccessStore(dataFolder: folder).isAllowed()
    XCTAssertFalse(allowed)
  }

  func testASaveThatCannotBeWrittenThrowsAndChangesNothing() async throws {
    try Data().write(to: folder)  // a file where the data folder should be
    let store = AutomationAccessStore(dataFolder: folder)
    do {
      try await store.setAllowed(true, generation: 1)
      XCTFail("writing into a file must fail")
    } catch {}
    let allowed = await store.isAllowed()
    XCTAssertFalse(allowed)
  }
}
