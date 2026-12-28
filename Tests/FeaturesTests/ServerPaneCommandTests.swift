import XCTest

/// What the menus, the keys and the slow second click offer for the items
/// of a server folder and of an archive: Rename and Delete go by one rule
/// of the pane (`renamesAndDeletesItems`).
@MainActor
final class ServerPaneCommandTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var registry: CommandRegistry!

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
  }

  override func tearDown() { harness.tearDown() }

  /// A pane on the WebDAV fixture: the folder "Photos" and "Café notes.txt".
  private func remotePane() async throws -> PaneModel {
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/files/me/", user: "me")
    try await servers.save(server, secret: "pw")
    StubURLProtocol.install { WebDAVTests.listingHandler($0) }
    let providers = ProviderRegistry(
      [LocalFileSystemProvider(), harness.archives] + servers.providers)
    harness.undo.installRemote(RemoteOperationsBridge(servers.providers))
    let pane = harness.makePane(at: try XCTUnwrap(server.rootURL), providers: providers)
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 2 }
    XCTAssertTrue(listed)
    return pane
  }

  private func sent(_ method: String) -> [StubURLProtocol.Recorded] {
    StubURLProtocol.requests.filter { $0.method == method }
  }

  private func offers(_ id: CommandID, _ pane: PaneModel, _ items: [FileItem]) -> Bool {
    registry.isEnabled(id, pane: pane, selection: items)
  }

  func testAServerFolderOffersRenameAndDeleteForItsItems() async throws {
    let pane = try await remotePane()
    defer { pane.retire() }
    let file = try XCTUnwrap(pane.items.first { $0.name == "Café notes.txt" })
    pane.selection = [file.id]
    for id in [CommandID.rename, .moveToTrash, .deletePermanently, .copy] {
      XCTAssertTrue(offers(id, pane, [file]), id.rawValue)
    }
    // A cut and a duplicate need files on a disk.
    XCTAssertFalse(offers(.cut, pane, [file]))
    XCTAssertFalse(offers(.duplicate, pane, [file]))

    pane.selection = Set(pane.items.map(\.id))
    XCTAssertFalse(offers(.rename, pane, pane.items), "Batch Rename renames files on a disk")
    XCTAssertTrue(offers(.moveToTrash, pane, pane.items))
  }

  /// Buckets are made and removed in the storage's own console: a command
  /// that could only answer with an error is not offered.
  func testAListOfBucketsOffersNoRenameAndNoDelete() async throws {
    let server = RemoteServer(kind: .s3, name: "All", address: "", user: "AK", region: "us-east-1")
    try await servers.save(server, secret: "SK")
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(
        200,
        xml:
          "<ListAllMyBucketsResult><Buckets><Bucket><Name>alpha</Name></Bucket></Buckets></ListAllMyBucketsResult>"
      )
    }
    let pane = harness.makePane(
      at: try XCTUnwrap(server.rootURL), providers: ProviderRegistry(servers.providers))
    defer { pane.retire() }
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 1 }
    XCTAssertTrue(listed)
    pane.selection = Set(pane.items.map(\.id))
    for id in [CommandID.rename, .moveToTrash, .deletePermanently] {
      XCTAssertFalse(offers(id, pane, pane.items), id.rawValue)
    }
    pane.requestPermanentDelete()
    XCTAssertNil(pane.pendingPermanentDelete, "the keys go by the same rule")
  }

  func testRenameOnAServerSendsOneMoveAndUndoSendsItBack() async throws {
    let pane = try await remotePane()
    defer { pane.retire() }
    let file = try XCTUnwrap(pane.items.first { $0.name == "Café notes.txt" })
    pane.selection = [file.id]
    registry.perform(.rename, pane: pane)
    XCTAssertEqual(pane.renamingID, file.id, "the command opens the name field")
    pane.commitRename("Notes.txt")
    let renamed = await waitUntil { !self.sent("MOVE").isEmpty && !pane.isMutating }
    XCTAssertTrue(renamed)
    XCTAssertNil(pane.alertMessage)
    XCTAssertEqual(
      sent("MOVE").map { $0.headers["destination"] },
      ["https://cloud.example.com/dav/files/me/Notes.txt"])
    XCTAssertEqual(harness.undo.undoMenuTitle, "Undo Rename")
    await harness.undo.undo()
    XCTAssertEqual(
      sent("MOVE").last?.headers["destination"],
      "https://cloud.example.com/dav/files/me/Caf%C3%A9%20notes.txt")
  }

  /// A server has no Trash: Delete asks one time, says that the item goes
  /// at once, and the answer sends the DELETE.
  func testDeleteOnAServerAsksOneTimeAndIsPermanent() async throws {
    let pane = try await remotePane()
    defer { pane.retire() }
    pane.asksBeforeTrash = { true }
    let file = try XCTUnwrap(pane.items.first { $0.name == "Café notes.txt" })
    pane.selection = [file.id]
    registry.perform(.moveToTrash, pane: pane)
    XCTAssertNil(pane.pendingTrash, "no question about a Trash that the server does not have")
    XCTAssertEqual(pane.pendingPermanentDelete?.map(\.name), ["Café notes.txt"])
    XCTAssertEqual(
      pane.pendingDeleteMessage,
      "This item will be deleted immediately. You can’t undo this action.")
    XCTAssertTrue(sent("DELETE").isEmpty, "nothing goes before the answer")

    pane.confirmPermanentDelete()
    let deleted = await waitUntil { !self.sent("DELETE").isEmpty && !pane.isMutating }
    XCTAssertTrue(deleted)
    XCTAssertEqual(sent("DELETE").map(\.path), ["/dav/files/me/Café notes.txt"])
    XCTAssertNil(pane.alertMessage)
    XCTAssertFalse(harness.undo.canUndo, "nothing to undo after a permanent deletion")
  }

  func testDeletePermanentlyOnAServerAsksAndCancelSendsNothing() async throws {
    let pane = try await remotePane()
    defer { pane.retire() }
    let folder = try XCTUnwrap(pane.items.first { $0.name == "Photos" })
    pane.selection = [folder.id]
    registry.perform(.deletePermanently, pane: pane)
    XCTAssertEqual(pane.pendingPermanentDelete?.map(\.name), ["Photos"])
    pane.pendingPermanentDelete = nil  // Cancel
    pane.confirmPermanentDelete()
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertTrue(sent("DELETE").isEmpty)
  }

  /// A member that the server could not delete: the failure is said, not
  /// taken for a deleted folder.
  func testAFolderThatTheServerDeletedInPartIsReported() async throws {
    let pane = try await remotePane()
    defer { pane.retire() }
    let partial =
      "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/files/me/Photos/a.jpg</d:href><d:status>HTTP/1.1 423 Locked</d:status></d:response></d:multistatus>"
    StubURLProtocol.install { request in
      request.method == "DELETE"
        ? StubURLProtocol.Reply(207, xml: partial) : WebDAVTests.listingHandler(request)
    }
    let folder = try XCTUnwrap(pane.items.first { $0.name == "Photos" })
    pane.selection = [folder.id]
    pane.requestPermanentDelete()
    pane.confirmPermanentDelete()
    let said = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(said)
    XCTAssertTrue(pane.alertMessage?.contains("423") ?? false, pane.alertMessage ?? "")
    XCTAssertTrue(pane.alertMessage?.contains("a.jpg") ?? false, pane.alertMessage ?? "")
  }

  /// An archive is read-only here: no command and no click opens a name
  /// field that could only end in an error.
  func testInsideAnArchiveNothingOffersRenameOrDelete() async throws {
    let source = try harness.dir("src")
    try harness.file("a.txt", in: source)
    let zip = try harness.zip(source, as: "x.zip")
    let pane = await harness.pane()
    pane.open([zip.path])
    let entered = await waitUntil {
      pane.isInsideArchive && !pane.isLoading && pane.items.contains { $0.name == "a.txt" }
    }
    XCTAssertTrue(entered)
    let entry = try XCTUnwrap(pane.items.first { $0.name == "a.txt" })
    pane.selection = [entry.id]
    for id in [CommandID.rename, .moveToTrash, .deletePermanently] {
      XCTAssertFalse(offers(id, pane, [entry]), id.rawValue)
    }
    pane.beginRename()  // what the slow second click on the name calls
    XCTAssertNil(pane.renamingID)
    pane.requestTrash()
    pane.requestPermanentDelete()
    XCTAssertNil(pane.pendingTrash)
    XCTAssertNil(pane.pendingPermanentDelete)
    XCTAssertNil(pane.alertMessage)
  }
}
