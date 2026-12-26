import SwiftUI
import XCTest

/// The shared core: saved servers, credentials, the sidebar
/// rows, the undo bridge, and a pane on a server.
@MainActor
final class RemoteServersTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    StubURLProtocol.install { _ in StubURLProtocol.Reply(500) }
  }

  override func tearDown() { harness.tearDown() }

  func testRecordsURLsSlugsAndWhatTheyHold() throws {
    let dav = RemoteServer(
      kind: .webdav, name: "  ", address: "https://cloud.example.com:8443/remote.php/dav/files/me",
      user: "me")
    XCTAssertEqual(
      dav.rootURL?.absoluteString, "davs://cloud.example.com:8443/remote.php/dav/files/me/")
    XCTAssertEqual(dav.displayName, "cloud.example.com", "an empty name shows the host")
    XCTAssertTrue(
      dav.holds(
        try XCTUnwrap(URL(string: "davs://cloud.example.com:8443/remote.php/dav/files/me/Photos/")))
    )
    XCTAssertFalse(dav.holds(try XCTUnwrap(URL(string: "davs://cloud.example.com:8443/other/"))))
    XCTAssertFalse(
      dav.holds(try XCTUnwrap(URL(string: "davs://cloud.example.com/remote.php/dav/files/me/"))),
      "another port is another server")
    let plain = RemoteServer(
      kind: .webdav, name: "Plain", address: "http://files.local/", user: "u")
    XCTAssertEqual(plain.rootURL?.absoluteString, "dav://files.local/")
    let s3 = RemoteServer(kind: .s3, name: "My Backups (EU)!", address: "", user: "AK", bucket: "b")
    XCTAssertEqual(s3.slug, "my-backups-eu")
    XCTAssertEqual(s3.rootURL?.absoluteString, "s3://my-backups-eu/")
    XCTAssertTrue(s3.holds(try XCTUnwrap(URL(string: "s3://my-backups-eu/a/b/"))))
    let unnamed = RemoteServer(kind: .s3, name: "日本", address: "", user: "AK")
    XCTAssertEqual(unnamed.slug.count, 8, "no ASCII letters: the id's first block")
  }

  func testServersRoundTripWithTheirSecretsAndRemovalForgetsBoth() async throws {
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/", user: "me")
    try await servers.save(server, secret: "pw")
    XCTAssertEqual(servers.servers.map(\.name), ["Cloud"])
    XCTAssertEqual(try servers.credentials.secret(for: server.id), "pw")
    let reopened = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: servers.credentials)
    await reopened.load()
    XCTAssertEqual(reopened.servers, [server])
    var edited = server
    edited.name = "Cloud 2"
    try await servers.save(edited, secret: "pw2")
    XCTAssertEqual(servers.servers.map(\.name), ["Cloud 2"], "the same id is updated in place")
    XCTAssertEqual(try servers.credentials.secret(for: server.id), "pw2")
    await servers.remove(edited)
    XCTAssertTrue(servers.servers.isEmpty)
    XCTAssertNil(try servers.credentials.secret(for: server.id))
    let store = try RemoteServerStore(fileURL: harness.folderViewDatabaseURL)
    let left = try await store.all()
    XCTAssertTrue(left.isEmpty)
  }

  func testSecretsCarryALabelThatFollowsTheServerAndEditingKeepsTheSecret() async throws {
    let store = try XCTUnwrap(servers.credentials as? InMemoryCredentialStore)
    let dav = RemoteServer(
      kind: .webdav, name: "NAS", address: "https://nas.example.com/dav/", user: "me")
    try await servers.save(dav, secret: "pw")
    XCTAssertEqual(store.label(for: dav.id), CredentialLabel(server: dav))
    XCTAssertEqual(store.label(for: dav.id)?.name, "Ocelot — NAS")
    XCTAssertEqual(store.label(for: dav.id)?.kind, "WebDAV password")
    var renamed = dav
    renamed.name = "Home NAS"
    try await servers.save(renamed, secret: nil)
    XCTAssertEqual(try store.secret(for: dav.id), "pw", "no new secret keeps the saved one")
    XCTAssertEqual(store.label(for: dav.id)?.name, "Ocelot — Home NAS")
    let s3 = RemoteServer(
      kind: .s3, name: String(repeating: "x", count: 5_000), address: "", user: "AK")
    try await servers.save(s3, secret: "sk")
    XCTAssertEqual(store.label(for: s3.id)?.kind, "S3 secret access key")
    XCTAssertLessThanOrEqual(
      store.label(for: s3.id)?.name.count ?? .max, CredentialLabel.maxServerNameLength + 20)
    let unsaved = RemoteServer(
      kind: .webdav, name: "Open", address: "https://open.example.com/", user: "")
    try await servers.save(unsaved, secret: nil)
    XCTAssertNil(store.label(for: unsaved.id), "nothing stored, nothing labelled")
  }

  func testHostileRowsAndTheCap() async throws {
    let store = try RemoteServerStore(fileURL: harness.folderViewDatabaseURL)
    for index in 0..<(RemoteServerStore.capacity + 2) {
      try await store.save(
        RemoteServer(
          kind: .s3, name: "s\(index)", address: "", user: "k",
          created: Date(timeIntervalSinceReferenceDate: TimeInterval(index))))
    }
    let kept = try await store.all()
    XCTAssertEqual(kept.count, RemoteServerStore.capacity)
    XCTAssertEqual(kept.first?.name, "s2", "the oldest went")
    let database = try SQLiteDatabase(
      fileURL: harness.folderViewDatabaseURL, recreateIfDamaged: false)
    try database.execute(
      "INSERT INTO remote_servers (id, server, created) VALUES (?, ?, ?)",
      [.text("junk"), .text("{"), .double(0)])
    // A server of a kind this build does not know (a newer build's row).
    let known = RemoteServer(kind: .s3, name: "newer", address: "", user: "k")
    let encoded = String(decoding: try JSONEncoder().encode(known), as: UTF8.self)
      .replacingOccurrences(of: "\"s3\"", with: "\"ftp\"")
    XCTAssertTrue(encoded.contains("\"ftp\""), encoded)
    try database.execute(
      "INSERT INTO remote_servers (id, server, created) VALUES (?, ?, ?)",
      [.text(known.id.uuidString), .text(encoded), .double(1)])
    let cleaned = try await store.all()
    XCTAssertEqual(
      cleaned.count, RemoteServerStore.capacity, "neither the junk nor the unknown kind is listed")
    var count = 0
    try database.query("SELECT COUNT(*) FROM remote_servers") { count = Int($0.int(0)) }
    XCTAssertEqual(
      count, RemoteServerStore.capacity + 2,
      "but kept: a row a newer build wrote must survive a downgrade, with its secret")

    let long = RemoteServer(
      kind: .s3, name: "caps", address: "", user: String(repeating: "u", count: 400),
      region: String(repeating: "r", count: 100), bucket: String(repeating: "b", count: 300))
    try await store.save(long)
    let all = try await store.all()
    let saved = try XCTUnwrap(all.first { $0.name == "caps" })
    XCTAssertEqual(saved.user.count, RemoteServer.maxUserLength)
    XCTAssertEqual(saved.region.count, RemoteServer.maxRegionLength)
    XCTAssertEqual(saved.bucket.count, RemoteServer.maxBucketLength)
  }

  /// Two S3 servers with one slug would share a pane address, and operations
  /// on one would reach the other: the second name is refused.
  func testTwoS3ServersCannotShareAnAddress() async throws {
    let servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore())
    try await servers.save(
      RemoteServer(kind: .s3, name: "Backup", address: "", user: "a"), secret: "s")
    do {
      try await servers.save(
        RemoteServer(kind: .s3, name: "backup!", address: "", user: "b"), secret: "s")
      XCTFail("same letters and digits → same slug")
    } catch RemoteServers.Failure.nameTaken(let name) {
      XCTAssertEqual(name, "Backup")
    }
    let first = try XCTUnwrap(servers.servers.first)
    var renamed = first
    renamed.name = "Backup 2"
    try await servers.save(renamed, secret: nil)
    XCTAssertEqual(servers.servers.count, 1, "a server may keep (or change) its own name")
    try await servers.save(
      RemoteServer(kind: .webdav, name: "Backup", address: "https://b.example.com/dav/", user: "c"),
      secret: "s")
    XCTAssertEqual(servers.servers.count, 2, "WebDAV servers are addressed by host, not by name")
  }

  func testSidebarRowsAnswerForTheirServersOnly() async throws {
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/", user: "me")
    try await servers.save(server, secret: "pw")
    let inside = try XCTUnwrap(URL(string: "davs://cloud.example.com/dav/Photos/"))
    let id = try XCTUnwrap(servers.selectionID(for: inside))
    XCTAssertEqual(servers.url(forSelectionID: id), server.rootURL)
    XCTAssertNil(
      servers.selectionID(for: try XCTUnwrap(URL(string: "davs://elsewhere.example.com/"))))
    XCTAssertNil(servers.url(forSelectionID: "/Users/me"))
    XCTAssertEqual(SidebarView.selectionID(for: inside, servers: servers), id)
    XCTAssertEqual(
      SidebarView.selectionID(
        for: try XCTUnwrap(URL(string: "davs://elsewhere.example.com/")), servers: servers),
      "ocelot://remote",
      "a server reached by address lights up no local row")
    XCTAssertEqual(SidebarView.selectionID(for: harness.root, servers: servers), harness.root.path)
  }

  func testTheUndoBridgeRenamesThroughTheProviderAndTheStackInvertsIt() async throws {
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/", user: "me")
    try await servers.save(server, secret: "pw")
    StubURLProtocol.install { request in
      request.method == "PROPFIND"
        ? StubURLProtocol.Reply(207, xml: WebDAVTests.cloudServer) : StubURLProtocol.Reply(201)
    }
    let bridge = RemoteOperationsBridge(servers.providers)
    let operations = FileOperations(remote: bridge)
    let root = try XCTUnwrap(server.rootURL)
    let file = root.appendingPathComponent("a.txt")
    let renamed = try await Task.detached { try operations.rename(file, to: "b.txt") }.value
    XCTAssertEqual(renamed.lastPathComponent, "b.txt")
    XCTAssertEqual(StubURLProtocol.requests.last?.method, "MOVE")
    let inverse = try await Task.detached {
      try UndoStack.applyInverse(of: .rename(from: file, to: renamed), using: operations)
    }.value
    XCTAssertEqual(inverse, .rename(from: renamed, to: file))
    XCTAssertEqual(
      StubURLProtocol.requests.last?.headers["destination"], "https://cloud.example.com/dav/a.txt")
    let moved = try await Task.detached {
      try operations.moveItem(file, into: root.appendingPathComponent("Photos", isDirectory: true))
    }.value
    XCTAssertEqual(moved.path, "/dav/Photos/a.txt")
  }

  // MARK: A pane on a server

  private func remotePane() async throws -> (pane: PaneModel, root: URL) {
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/files/me/", user: "me")
    try await servers.save(server, secret: "pw")
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, body: Data("downloaded".utf8))
        : WebDAVTests.listingHandler(request)
    }
    let registry = ProviderRegistry(
      [LocalFileSystemProvider(), harness.archives] + servers.providers)
    let root = try XCTUnwrap(server.rootURL)
    let pane = harness.makePane(at: root, providers: registry)
    let listed = await waitUntil { !pane.isLoading && !pane.items.isEmpty }
    XCTAssertTrue(listed)
    return (pane, root)
  }

  func testAPaneListsAServerPollsItAndKnowsItsPlace() async throws {
    let (pane, root) = try await remotePane()
    defer { pane.retire() }
    XCTAssertTrue(pane.isRemote)
    XCTAssertTrue(pane.isNetworkVolume, "a server is polled like a share")
    XCTAssertEqual(pane.items.map(\.name), ["Photos", "Café notes.txt"])
    XCTAssertEqual(pane.title, "cloud.example.com", "the host at the server's root")
    XCTAssertTrue(pane.directoryWritable)
    XCTAssertEqual(
      pane.sessionPath, StandardLocations.home.path, "sessions restore to Home, not to a server")
    XCTAssertEqual(pane.networkVolumeName, "cloud.example.com")
    XCTAssertEqual(
      RemoteURL.segments(of: root.appendingPathComponent("Photos/2026", isDirectory: true)).map(
        \.title),
      ["cloud.example.com", "dav", "files", "me", "Photos", "2026"])
    XCTAssertFalse(pane.canGoUp, "the server's base folder is its top")
    XCTAssertTrue(pane.isRemoteRoot)
    pane.navigate(to: root.appendingPathComponent("Photos", isDirectory: true))
    XCTAssertEqual(pane.parentURL, root)
    XCTAssertFalse(pane.isRemoteRoot)
    XCTAssertEqual(pane.title, "Photos")
    pane.goUp()
    XCTAssertEqual(pane.currentURL, root)
    pane.searchText = "café"
    let found = await waitUntil { pane.showsSearchResults && pane.items.count == 1 }
    XCTAssertTrue(found, "search narrows the listing by name")
    XCTAssertEqual(pane.items.first?.name, "Café notes.txt")
    pane.clearSearch()
  }

  /// Undo of a download is the undo of a copy: what landed goes to the
  /// Trash. It must not go back into the temporary folder the download came
  /// through, which is emptied after a day.
  func testCopyingOffAServerDownloadsAndCopiesIntoPlaceWithUndo() async throws {
    let (pane, root) = try await remotePane()
    defer { pane.retire() }
    let target = try harness.dir("landing")
    let remote = root.appendingPathComponent("Café notes.txt")
    let record = await pane.transfer([remote], kind: .copy, into: target)
    XCTAssertNotNil(record)
    let landed = target.appendingPathComponent("Café notes.txt")
    XCTAssertEqual(try String(contentsOf: landed, encoding: .utf8), "downloaded")
    XCTAssertTrue(StubURLProtocol.requests.contains { $0.method == "GET" })
    let download = RemoteCache.defaultRoot
      .appendingPathComponent(TemporaryFolders.hashName(remote.absoluteString))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: download.path), "the download is not kept twice")

    try Data("downloaded, then edited".utf8).write(to: landed)
    await harness.undo.undo()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: landed.path),
      "the landed copy is undone like a local paste")
    let trashed = harness.trash.appendingPathComponent("Café notes.txt")
    XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "downloaded, then edited")
  }

  /// A server folder with two names that are one on a Mac lands whole, and
  /// the window says so once the items are in place; a second such copy
  /// joins the same notice.
  func testAFolderWithNamesThatAreOneOnAMacLandsWholeAndTheWindowSaysSoOnce() async throws {
    let (pane, root) = try await remotePane()
    defer { pane.retire() }
    let window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    defer { window.retire() }
    pane.window = window
    let photos = """
      <?xml version="1.0"?>
      <d:multistatus xmlns:d="DAV:">
        <d:response><d:href>/dav/files/me/Photos/</d:href>
          <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
        </d:response>
        <d:response><d:href>/dav/files/me/Photos/Report.pdf</d:href>
          <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>30</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
        </d:response>
        <d:response><d:href>/dav/files/me/Photos/report.pdf</d:href>
          <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>30</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
        </d:response>
      </d:multistatus>
      """
    StubURLProtocol.install { request in
      if request.method == "GET" {
        return StubURLProtocol.Reply(200, body: Data(request.path.utf8))
      }
      if request.method == "PROPFIND", request.path == "/dav/files/me/Photos/" {
        return StubURLProtocol.Reply(207, xml: photos)
      }
      return WebDAVTests.listingHandler(request)
    }
    let folder = root.appendingPathComponent("Photos", isDirectory: true)
    let target = try harness.dir("landing")
    let record = await pane.transfer([folder], kind: .copy, into: target)
    XCTAssertNotNil(record)
    let landed = target.appendingPathComponent("Photos")
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: landed.path)),
      ["Report.pdf", "report 2.pdf"])
    for (name, served) in [("Report.pdf", "Report.pdf"), ("report 2.pdf", "report.pdf")] {
      XCTAssertEqual(
        try String(contentsOf: landed.appendingPathComponent(name), encoding: .utf8),
        "/dav/files/me/Photos/\(served)", "\(name) holds its own file")
    }
    let said = try XCTUnwrap(window.notices.shownText(.info))
    XCTAssertTrue(said.contains("report 2.pdf") && said.contains("Report.pdf"), said)
    XCTAssertNil(window.notices.shownText(.warning), "nothing went wrong")

    _ = await pane.transfer([folder], kind: .copy, into: try harness.dir("again"))
    XCTAssertEqual(window.notices.stacks.map(\.count), [1], "the second copy joins the notice")
    XCTAssertTrue(window.notices.shownText(.info)?.contains("(2)") == true)
  }

  /// The status bar says what the wait is for: a download into a folder on
  /// this Mac is no extraction, whichever pane shows it.
  func testADownloadIntoAFolderOnThisMacSaysDownloading() async throws {
    let (remote, root) = try await remotePane()
    defer { remote.retire() }
    // Long enough for the polling below to see the download in flight.
    let slowDownload: TimeInterval = 0.5
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return WebDAVTests.listingHandler(request) }
      Thread.sleep(forTimeInterval: slowDownload)
      return StubURLProtocol.Reply(200, body: Data("downloaded".utf8))
    }
    let target = try harness.dir("landing")
    let local = harness.makePane(at: target, providers: remote.providers)
    defer { local.retire() }
    let seen = Task { @MainActor in
      _ = await waitUntil { local.localCopyProgress != nil }
      return local.localCopyProgress?.activity
    }
    _ = await local.transfer(
      [root.appendingPathComponent("Café notes.txt")], kind: .copy, into: target)
    let activity = await seen.value
    XCTAssertEqual(activity, .downloading)
    XCTAssertNil(local.localCopyProgress, "the status bar is clear once the copy is here")
  }

  func testCopyingOntoAServerUploadsAndWithinAServerMovesWithUndo() async throws {
    let (pane, root) = try await remotePane()
    defer { pane.retire() }
    let local = try harness.file("up.txt", bytes: 4)
    _ = await pane.transfer([local], kind: .copy, into: root)
    let put = try XCTUnwrap(StubURLProtocol.requests.last { $0.method == "PUT" })
    XCTAssertEqual(put.path, "/dav/files/me/up.txt")
    XCTAssertEqual(put.body?.count, 4)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: local.path), "a copy leaves the local file")

    let file = root.appendingPathComponent("Café notes.txt")
    let photos = root.appendingPathComponent("Photos", isDirectory: true)
    _ = await pane.transfer([file], kind: .move, into: photos)
    let settled = await waitUntil { !pane.isMutating }
    XCTAssertTrue(settled)
    XCTAssertEqual(
      StubURLProtocol.requests.last { $0.method == "MOVE" }?.headers["destination"],
      "https://cloud.example.com/dav/files/me/Photos/Caf%C3%A9%20notes.txt")
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "Move"))"))
    harness.undo.installRemote(RemoteOperationsBridge(servers.providers))
    await harness.undo.undo()
    XCTAssertNil(harness.undo.lastError, harness.undo.lastError ?? "")
    XCTAssertEqual(
      StubURLProtocol.requests.last { $0.method == "MOVE" }?.headers["destination"],
      "https://cloud.example.com/dav/files/me/Caf%C3%A9%20notes.txt", "undo moves it back")
  }

  /// A database that will not open is told to the user, and the next call
  /// tries again: a failure must not silence saved servers for the whole run.
  func testAFailingDatabaseIsReportedAndTriedAgain() async throws {
    let database = harness.root.appendingPathComponent("servers.sqlite")
    try "not a database".write(to: database, atomically: true, encoding: .utf8)
    let servers = RemoteServers(databaseURL: database, credentials: InMemoryCredentialStore())
    var failures: [String] = []
    servers.onFailure = { failures.append($0) }
    await servers.load()
    XCTAssertEqual(failures.count, 1, "the user learns that saved servers are unavailable")
    try FileManager.default.removeItem(at: database)
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/", user: "me")
    try await servers.save(server, secret: "pw")
    XCTAssertEqual(servers.servers.count, 1, "the store is opened again once it can be")
  }

  /// A new server whose password the Keychain refuses is not left saved
  /// without it; a removed server whose password stays says so.
  func testSecretsFollowTheirRowAndFailuresAreTold() async throws {
    let refusing = RefusingStore()
    let servers = RemoteServers(databaseURL: harness.folderViewDatabaseURL, credentials: refusing)
    var failures: [String] = []
    servers.onFailure = { failures.append($0) }
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/", user: "me")
    do {
      try await servers.save(server, secret: "pw")
      XCTFail("the Keychain refused")
    } catch {}
    XCTAssertTrue(servers.servers.isEmpty)
    let reopened = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore())
    await reopened.load()
    XCTAssertTrue(reopened.servers.isEmpty, "the row was taken out again")

    refusing.refuses = false
    try await servers.save(server, secret: "pw")
    refusing.refuses = true
    await servers.remove(server)
    XCTAssertTrue(servers.servers.isEmpty, "the row goes")
    XCTAssertTrue(failures.contains { $0.contains("stays in the Keychain") }, "\(failures)")
  }
}

/// A Keychain that refuses writes and deletes while `refuses` is set.
private final class RefusingStore: CredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private let inner = InMemoryCredentialStore()
  // Guarded by `lock`.
  private var refusing = true
  var refuses: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return refusing
    }
    set {
      lock.lock()
      refusing = newValue
      lock.unlock()
    }
  }
  func secret(for serverID: UUID) throws -> String? { try inner.secret(for: serverID) }
  func setSecret(_ secret: String, for serverID: UUID, label: CredentialLabel) throws {
    if refuses { throw CredentialError.keychain(-25308) }
    try inner.setSecret(secret, for: serverID, label: label)
  }
  func relabel(_ serverID: UUID, label: CredentialLabel) throws {}
  func removeSecret(for serverID: UUID) throws {
    if refuses { throw CredentialError.keychain(-25308) }
    try inner.removeSecret(for: serverID)
  }
}

/// The Keychain items belong to the data folder every build shares, so their
/// names never follow the running copy's bundle id (here the test runner's).
final class KeychainServiceNameTests: XCTestCase {
  func testTheNamesAreTheReleasedAppsInEveryBuild() {
    XCTAssertNotEqual(AppIdentity.bundleID, AppIdentity.releaseBundleID)
    XCTAssertEqual(KeychainCredentialStore.service, "app.getocelot.OcelotFM.servers")
    XCTAssertEqual(KeychainConsentKey.service, "app.getocelot.OcelotFM.plugin-consents")
  }
}

/// The Keychain store refuses an oversized secret before it reaches the
/// Keychain (this test never touches the user's).
final class KeychainCredentialStoreLimitTests: XCTestCase {
  func testAnOversizedSecretIsRefusedBeforeTheKeychain() {
    let tooLong = String(repeating: "a", count: KeychainCredentialStore.maxSecretBytes + 1)
    XCTAssertThrowsError(
      try KeychainCredentialStore().setSecret(
        tooLong, for: UUID(), label: CredentialLabel(name: "x", kind: "y"))
    ) { error in
      guard case CredentialError.tooLong = error else { return XCTFail("\(error)") }
    }
  }
}
