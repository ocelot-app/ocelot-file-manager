import AppKit
import XCTest

/// Items dragged from a pane on a server: a folder on this Mac gets a copy,
/// and what cannot be done is refused, never accepted and then forgotten.
@MainActor
final class RemoteDropTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var file: URL!
  var target: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/files/me/", user: "me")
    try await servers.save(server, secret: "pw")
    file = try XCTUnwrap(server.rootURL).appendingPathComponent("Café notes.txt")
    target = try harness.dir("target")
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, body: Data("downloaded".utf8))
        : WebDAVTests.listingHandler(request)
    }
  }

  override func tearDown() { harness.tearDown() }

  /// The pane that takes the drop, with the items as the drag's payload gives them.
  private func drop(_ keys: InputSnapshot = .plain, into destination: URL) async throws
    -> (pane: PaneModel, taken: Bool)
  {
    let providers = ProviderRegistry(
      [LocalFileSystemProvider(), harness.archives] + servers.providers)
    let pane = harness.makePane(at: target, providers: providers)
    let listed = await waitUntil { !pane.isLoading }
    XCTAssertTrue(listed)
    let payload = try XCTUnwrap(
      DragDrop.encodeInternal([file], allowing: DragDrop.ownOperations))
    let urls = try XCTUnwrap(DragDrop.decodeInternal(payload))
    XCTAssertEqual(urls, [file], "the item survives its trip through the pasteboard")
    let dropped = DroppedItems(urls: urls, isInternal: true)
    return (pane, pane.handleDrop(dropped, into: destination, keys: keys))
  }

  private func namesInTarget() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: target.path)
  }

  func testAFileDroppedOnAFolderOfThisMacIsDownloaded() async throws {
    let (pane, taken) = try await drop(into: target)
    defer { pane.retire() }
    XCTAssertTrue(taken)
    let landed = target.appendingPathComponent("Café notes.txt")
    let done = await waitUntil {
      FileManager.default.fileExists(atPath: landed.path) && !self.harness.operations.isRunning
    }
    let requests = StubURLProtocol.requests.map { "\($0.method) \($0.path)" }
    XCTAssertTrue(
      done,
      "running: \(harness.operations.isRunning), alert: \(pane.alertMessage ?? "none"), \(requests)"
    )
    XCTAssertEqual(try String(contentsOf: landed, encoding: .utf8), "downloaded")
    XCTAssertFalse(StubURLProtocol.requests.contains { ["DELETE", "MOVE"].contains($0.method) })
    XCTAssertTrue(harness.undo.canUndo)
  }

  func testAliasKeysMakeNothing() async throws {
    let (pane, taken) = try await drop(
      InputSnapshot(isCommandDown: true, isOptionDown: true), into: target)
    defer { pane.retire() }
    XCTAssertFalse(taken)
    try await Task.sleep(for: .milliseconds(200))  // proving that nothing happens
    XCTAssertEqual(try namesInTarget(), [])
    XCTAssertFalse(StubURLProtocol.requests.contains { $0.method == "GET" })
    XCTAssertNil(pane.alertMessage)
  }

  func testAFolderOfAServerTakesNoItemsOfAServer() async throws {
    let folder = file.deletingLastPathComponent().appendingPathComponent(
      "Photos", isDirectory: true)
    let (pane, taken) = try await drop(into: folder)
    defer { pane.retire() }
    XCTAssertFalse(taken)
    try await Task.sleep(for: .milliseconds(200))  // proving that nothing is sent
    XCTAssertFalse(
      StubURLProtocol.requests.contains { ["COPY", "MOVE", "PUT", "GET"].contains($0.method) })
  }
}
