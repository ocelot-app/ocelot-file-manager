import XCTest

/// The share names a server listed last, kept in the user's database so a
/// Mac that lists nothing without a mounted share still shows them.
final class NetworkShareMemoryTests: XCTestCase {
  var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  private var databaseURL: URL { root.appendingPathComponent("OcelotFM.sqlite") }

  func testNamesSurviveARestartAndAreKeptPerServer() async {
    let first = NetworkShareMemory(fileURL: databaseURL)
    await first.remember(["member", "Папка «Общие» (Studio)"], of: "smb://mac")
    await first.remember(["Photos"], of: "smb://nas")
    let second = NetworkShareMemory(fileURL: databaseURL)
    let mac = await second.shares(of: "smb://mac")
    let nas = await second.shares(of: "smb://nas")
    let unknown = await second.shares(of: "smb://other")
    XCTAssertEqual(mac, ["member", "Папка «Общие» (Studio)"])
    XCTAssertEqual(nas, ["Photos"])
    XCTAssertEqual(unknown, [])
  }

  /// A hostile or broken list is cleaned like a listing: no empty, path-like
  /// or oversized names, no duplicates, at most `maxShares`.
  func testNamesAreCleanedAndCapped() async {
    let memory = NetworkShareMemory(fileURL: databaseURL)
    let long = String(repeating: "a", count: NetworkShare.maxNameLength + 1)
    await memory.remember(["", "a/b", long, "ok", "ok"], of: "smb://mac")
    let kept = await memory.shares(of: "smb://mac")
    XCTAssertEqual(kept, ["ok"])
    let many = (0..<(NetworkShare.maxShares + 5)).map { "share \($0)" }
    await memory.remember(many, of: "smb://big")
    let capped = await NetworkShareMemory(fileURL: databaseURL).shares(of: "smb://big")
    XCTAssertEqual(capped.count, NetworkShare.maxShares)
    XCTAssertEqual(NetworkShareMemory.decode("not json"), [])
    XCTAssertEqual(NetworkShareMemory.decode("[\"x\", 3]"), [])
  }

  func testTheLeastRecentlySeenServersGoBeyondCapacity() async {
    let memory = NetworkShareMemory(fileURL: databaseURL)
    let start = Date(timeIntervalSinceReferenceDate: 0)
    for index in 0...NetworkShareMemory.capacity {
      await memory.remember(
        ["s"], of: "smb://\(index)", now: start.addingTimeInterval(Double(index)))
    }
    let reopened = NetworkShareMemory(fileURL: databaseURL)
    let oldest = await reopened.shares(of: "smb://0")
    let newest = await reopened.shares(of: "smb://\(NetworkShareMemory.capacity)")
    XCTAssertEqual(oldest, [])
    XCTAssertEqual(newest, ["s"])
  }

  /// No database (or one that will not open): names live for this run.
  func testWithoutADatabaseNamesStayInMemory() async throws {
    let memory = NetworkShareMemory(fileURL: nil)
    await memory.remember(["member"], of: "smb://mac")
    let kept = await memory.shares(of: "smb://mac")
    XCTAssertEqual(kept, ["member"])
    let blocker = root.appendingPathComponent("file")
    try Data().write(to: blocker)
    let unopenable = NetworkShareMemory(fileURL: blocker.appendingPathComponent("db.sqlite"))
    await unopenable.remember(["member"], of: "smb://mac")
    let fromMemory = await unopenable.shares(of: "smb://mac")
    XCTAssertEqual(fromMemory, ["member"])
  }
}
