import XCTest

final class UpdatePreferencesStoreTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("UpdatePreferencesTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  private var file: URL { folder.appendingPathComponent(UpdatePreferencesStore.fileName) }

  func testWithoutAFileTheChecksAreOnAndNoneHappenedYet() async {
    let preferences = await UpdatePreferencesStore(dataFolder: folder).load()
    XCTAssertTrue(preferences.checksAutomatically)
    XCTAssertNil(preferences.lastCheck)
  }

  func testWhatWasSavedIsReadByTheNextLaunch() async throws {
    let checked = Date(timeIntervalSince1970: 1_800_000_000)
    try await UpdatePreferencesStore(dataFolder: folder).save(
      UpdatePreferences(checksAutomatically: false, lastCheck: checked))
    let again = await UpdatePreferencesStore(dataFolder: folder).load()
    XCTAssertEqual(again, UpdatePreferences(checksAutomatically: false, lastCheck: checked))
  }

  func testADamagedOrOversizedFileLeavesTheChecksOn() async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{ not json".utf8).write(to: file)
    let damaged = await UpdatePreferencesStore(dataFolder: folder).load()
    XCTAssertEqual(damaged, UpdatePreferences())
    let padded =
      #"{"checksAutomatically": false, "padding": ""#
      + String(repeating: "x", count: UpdatePreferencesStore.maxBytes) + #""}"#
    try Data(padded.utf8).write(to: file)
    let oversized = await UpdatePreferencesStore(dataFolder: folder).load()
    XCTAssertTrue(oversized.checksAutomatically)
  }

  func testACheckIsDueOnceADayAndNeverPostponedByAFutureDate() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 24 * 60 * 60
    func due(_ last: Date?) -> Bool {
      UpdatePreferences(lastCheck: last).isCheckDue(now: now, interval: day)
    }
    XCTAssertTrue(due(nil))
    XCTAssertTrue(due(now.addingTimeInterval(-day)))
    XCTAssertTrue(due(now.addingTimeInterval(-3 * day)))
    XCTAssertFalse(due(now.addingTimeInterval(-day + 60)))
    XCTAssertFalse(due(now))
    XCTAssertTrue(
      due(now.addingTimeInterval(365 * day)), "a date ahead of the clock is not a check")
  }
}
