import AppKit
import XCTest

/// The MCP tools on the app's side, headless: what an answer holds (and
/// never holds), the caps, and the endpoint checking a request again.
@MainActor
final class AutomationToolsTests: XCTestCase {
  var harness: PaneHarness!
  var session: SessionCoordinator!
  var window: WindowState?
  /// Held here: ScriptingContext keeps it weakly.
  let opener = WindowOpener()

  override func setUpWithError() throws {
    harness = try PaneHarness()
    session = SessionCoordinator(persistence: try harness.makePersistence())
    ScriptingContext.install(session: session, opener: opener)
  }

  override func tearDown() {
    for tab in window?.tabs ?? [] { tab.retire() }
    harness.tearDown()
  }

  private func openWindow() async -> WindowState {
    let made = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    session.register(made)
    window = made
    await made.activePane.reloadAndWait()
    return made
  }

  private func result(_ request: AutomationRequest) async throws -> JSONValue {
    switch await AutomationTools.perform(request) {
    case .success(let value): return value
    case .failure(let message): throw ScriptingContext.Failure.badInput(message)
    }
  }

  private func failure(_ request: AutomationRequest) async -> String? {
    if case .failure(let message) = await AutomationTools.perform(request) { return message }
    return nil
  }

  func testWithoutAWindowEveryReadSaysSo() async {
    for request: AutomationRequest in [.getSelection, .getFrontWindow] {
      let message = await failure(request)
      XCTAssertEqual(message, "No Ocelot window is open.")
    }
    let windows = try? await result(.listWindows)
    XCTAssertEqual(windows?["count"], .number(0))
  }

  func testTheSelectionNamesItemsButNeverTheirContents() async throws {
    let file = try harness.file("secret.txt", bytes: 5)
    try harness.dir("Folder")
    let window = await openWindow()
    window.activePane.selection = Set(window.activePane.items.map(\.id))
    let answer = try await result(.getSelection)
    XCTAssertEqual(answer["count"], .number(2))
    XCTAssertEqual(answer["truncated"], .bool(false))
    XCTAssertEqual(answer["folder"]?["path"], .string(window.activePane.currentURL.path))
    guard case .array(let items) = answer["items"] else { return XCTFail("items") }
    let text = try XCTUnwrap(items.first { $0["name"] == .string("secret.txt") })
    XCTAssertEqual(text["path"], .string(file.standardizedFileURL.path))
    XCTAssertEqual(text["size"], .number(5))
    XCTAssertEqual(text["isFolder"], .bool(false))
    XCTAssertNotNil(text["modified"]?.stringValue)
    let data = try JSONEncoder().encode(answer)
    XCTAssertNil(String(data: data, encoding: .utf8)?.range(of: "AAAAA"), "no file contents")
  }

  func testALongSelectionIsCutAndSaysHowLongItWas() async throws {
    let count = AutomationLimits.maxListedItems + 1
    for index in 0..<count { try harness.file("f\(index).txt") }
    let window = await openWindow()
    window.activePane.selection = Set(window.activePane.items.map(\.id))
    let answer = try await result(.getSelection)
    XCTAssertEqual(answer["count"], .number(Double(count)))
    XCTAssertEqual(answer["truncated"], .bool(true))
    guard case .array(let items) = answer["items"] else { return XCTFail("items") }
    XCTAssertEqual(items.count, AutomationLimits.maxListedItems)
  }

  func testTheFrontWindowAndTheWindowList() async throws {
    let photos = try harness.dir("Photos")
    let window = await openWindow()
    window.newTab(startingAt: photos)
    let front = try await result(.getFrontWindow)
    XCTAssertEqual(front["folder"]?["path"], .string(photos.standardizedFileURL.path))
    XCTAssertEqual(front["view"], .string("list"))
    XCTAssertEqual(front["tabCount"], .number(2))
    guard case .array(let tabs) = front["tabs"] else { return XCTFail("tabs") }
    XCTAssertEqual(tabs.map { $0["active"] }, [.bool(false), .bool(true)])
    XCTAssertEqual(tabs.map { $0["number"] }, [.number(1), .number(2)])
    let list = try await result(.listWindows)
    XCTAssertEqual(list["count"], .number(1))
  }

  func testOpenFolderOpensOnlyFolders() async throws {
    let window = await openWindow()
    let docs = try harness.dir("Docs")
    let file = try harness.file("a.txt")
    let onFile = await failure(.openFolder(path: file.path))
    XCTAssertNotNil(onFile, "a file is not a folder")
    let onNothing = await failure(.openFolder(path: docs.path + "/missing"))
    XCTAssertNotNil(onNothing)
    XCTAssertEqual(window.tabs.count, 1)
    let answer = try await result(.openFolder(path: docs.path))
    XCTAssertEqual(answer["opened"], .string(docs.standardizedFileURL.path))
    XCTAssertEqual(window.tabs.count, 2, "the tab exists when the answer comes")
    XCTAssertEqual(answer["window"]?["tabCount"], .number(2))
    XCTAssertEqual(answer["window"]?["folder"]?["path"], .string(docs.standardizedFileURL.path))
  }

  // MARK: Tabs

  func testNavigateShowsTheFolderInTheActiveTab() async throws {
    let window = await openWindow()
    let start = window.activePane.currentURL
    let docs = try harness.dir("Docs")
    let answer = try await result(.navigate(path: docs.path))
    XCTAssertEqual(window.tabs.count, 1, "no new tab")
    XCTAssertEqual(window.activePane.currentURL, docs.standardizedFileURL)
    XCTAssertEqual(answer["folder"]?["path"], .string(docs.standardizedFileURL.path))
    window.activePane.goBack()
    XCTAssertEqual(window.activePane.currentURL, start, "Back returns, as after a click")
  }

  func testNavigateRefusesWhatIsNotAFolderAndLeavesThePane() async throws {
    let window = await openWindow()
    let start = window.activePane.currentURL
    let file = try harness.file("a.txt")
    let onFile = await failure(.navigate(path: file.path))
    XCTAssertNotNil(onFile)
    let onNothing = await failure(.navigate(path: harness.root.path + "/missing"))
    XCTAssertNotNil(onNothing)
    XCTAssertEqual(window.activePane.currentURL, start)
  }

  func testNavigateWithoutAWindowSaysSo() async throws {
    let docs = try harness.dir("Docs")
    let message = await failure(.navigate(path: docs.path))
    XCTAssertEqual(message, "No Ocelot window is open.")
  }

  func testSeveralFoldersOpenAsTabsAndTheAgentSwitchesBetweenThem() async throws {
    let window = await openWindow()
    let folders = try ["A", "B", "C"].map { try harness.dir($0) }
    for folder in folders { _ = try await result(.openFolder(path: folder.path)) }
    XCTAssertEqual(window.tabs.count, 4)
    let answer = try await result(.activateTab(number: 2))
    XCTAssertEqual(window.activePane.currentURL, folders[0].standardizedFileURL)
    guard case .array(let tabs) = answer["tabs"] else { return XCTFail("tabs") }
    XCTAssertEqual(tabs.map { $0["active"] }, [false, true, false, false].map(JSONValue.bool))
  }

  func testCloseTabKeepsTheLastOneAndRefusesTabsThatAreNotThere() async throws {
    let window = await openWindow()
    let docs = try harness.dir("Docs")
    window.newTab(startingAt: docs)
    let outOfRange = await failure(.closeTab(number: 3))
    XCTAssertNotNil(outOfRange)
    let switchOutOfRange = await failure(.activateTab(number: 3))
    XCTAssertNotNil(switchOutOfRange)
    XCTAssertEqual(window.tabs.count, 2)
    let answer = try await result(.closeTab(number: 1))
    XCTAssertEqual(window.tabs.count, 1)
    XCTAssertEqual(answer["tabCount"], .number(1))
    XCTAssertEqual(window.activePane.currentURL, docs.standardizedFileURL)
    let last = await failure(.closeTab(number: 1))
    XCTAssertNotNil(last, "the window's last tab stays")
    XCTAssertEqual(window.tabs.count, 1)
  }

  func testRevealAndSelectRefuseWhatIsNotThere() async throws {
    let window = await openWindow()
    let file = try harness.file("a.txt")
    await window.activePane.reloadAndWait()
    let missing = harness.root.path + "/missing.txt"
    let revealed = await failure(.reveal(paths: [missing]))
    XCTAssertNotNil(revealed)
    let selectedMissing = await failure(.select(paths: [missing]))
    XCTAssertNotNil(selectedMissing)
    let selected = try await result(.select(paths: [file.standardizedFileURL.path]))
    XCTAssertEqual(selected["selected"], .number(1))
    XCTAssertEqual(window.activePane.selection, [file.standardizedFileURL.path])
  }

  // MARK: The endpoint

  /// Ocelot's switch, on, in the harness's own folder.
  private func allowedAccess() async throws -> AutomationAccessStore {
    let store = AutomationAccessStore(dataFolder: harness.root.appendingPathComponent("AppData"))
    try await store.setAllowed(true, generation: 1)
    return store
  }

  func testTheEndpointRefusesEverythingWhileAssistantsAreOff() async throws {
    _ = await openWindow()
    let target = NSAppleEventDescriptor.currentProcess()
    let event = try AutomationEvent.requestDescriptor(.listWindows, target: target)
    let off = AutomationAccessStore(dataFolder: harness.root.appendingPathComponent("AppData"))
    for access in [off, nil] {
      guard case .failure(let message) = await AutomationEndpoint.answer(event, access: access)
      else { return XCTFail("answered while off") }
      XCTAssertTrue(message.contains("turned off"), message)
    }
  }

  func testTheEndpointChecksTheRequestAgain() async throws {
    _ = await openWindow()
    let access = try await allowedAccess()
    let target = NSAppleEventDescriptor.currentProcess()
    let good = try AutomationEvent.requestDescriptor(.listWindows, target: target)
    guard case .success = await AutomationEndpoint.answer(good, access: access) else {
      return XCTFail("a valid request is answered")
    }
    let forged = NSAppleEventDescriptor(
      eventClass: AutomationEvent.eventClass, eventID: AutomationEvent.eventID,
      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    forged.setParam(
      NSAppleEventDescriptor(string: #"{"v":1,"tool":"open_folder","arguments":{"path":"x"}}"#),
      forKeyword: keyDirectObject)
    guard case .failure = await AutomationEndpoint.answer(forged, access: access) else {
      return XCTFail("a relative path from another sender is refused")
    }
  }
}
