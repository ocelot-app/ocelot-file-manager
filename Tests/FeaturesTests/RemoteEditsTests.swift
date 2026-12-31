import XCTest

/// One file on a pretend WebDAV server: it answers PROPFIND, GET and PUT the
/// way a server that honours `If-Match` and `If-None-Match` does.
final class FakeDAVFile: @unchecked Sendable {
  static let path = "/dav/files/me/report.txt"

  private let lock = NSLock()
  // Guarded by `lock`.
  private var body: Data?
  private var revision = 1
  private var honoursConditions = true
  private var namesTheWrittenVersion = false

  init(_ text: String) { body = Data(text.utf8) }

  var text: String? {
    lock.lock()
    defer { lock.unlock() }
    return body.map { String(decoding: $0, as: UTF8.self) }
  }

  /// Someone else writes the file.
  func write(_ text: String) {
    lock.lock()
    defer { lock.unlock() }
    body = Data(text.utf8)
    revision += 1
  }

  func delete() {
    lock.lock()
    defer { lock.unlock() }
    body = nil
  }

  /// A server that accepts every PUT whatever its headers say.
  func ignoreConditions() {
    lock.lock()
    defer { lock.unlock() }
    honoursConditions = false
  }

  /// The answer to a PUT names the ETag of the file it wrote.
  func nameTheWrittenVersion() {
    lock.lock()
    defer { lock.unlock() }
    namesTheWrittenVersion = true
  }

  private var etag: String { "\"v\(revision)\"" }

  func answer(_ request: StubURLProtocol.Recorded) -> StubURLProtocol.Reply {
    lock.lock()
    defer { lock.unlock() }
    guard request.path == Self.path else { return other(request) }
    switch request.method {
    case "PROPFIND":
      guard let body else { return StubURLProtocol.Reply(404) }
      return StubURLProtocol.Reply(207, xml: Self.entry(Self.path, size: body.count, etag: etag))
    case "GET":
      guard let body else { return StubURLProtocol.Reply(404) }
      return StubURLProtocol.Reply(200, body: body)
    case "PUT":
      if honoursConditions {
        if let wanted = request.headers["if-match"], body == nil || wanted != etag {
          return StubURLProtocol.Reply(412)
        }
        if request.headers["if-none-match"] == "*", body != nil {
          return StubURLProtocol.Reply(412)
        }
      }
      body = request.body ?? Data()
      revision += 1
      let headers = namesTheWrittenVersion ? ["ETag": etag] : [:]
      return StubURLProtocol.Reply(204, headers: headers)
    default: return StubURLProtocol.Reply(405)
    }
  }

  /// The folder lists the file; any other address takes a new file.
  private func other(_ request: StubURLProtocol.Recorded) -> StubURLProtocol.Reply {
    switch request.method {
    case "PROPFIND":
      let folder = Self.collection("/dav/files/me/")
      let file = body.map { Self.response(Self.path, size: $0.count, etag: etag) } ?? ""
      return StubURLProtocol.Reply(207, xml: Self.multistatus(folder + file))
    case "PUT": return StubURLProtocol.Reply(201)
    default: return StubURLProtocol.Reply(404)
    }
  }

  private static func multistatus(_ responses: String) -> String {
    "<d:multistatus xmlns:d=\"DAV:\">\(responses)</d:multistatus>"
  }

  private static func entry(_ href: String, size: Int, etag: String) -> String {
    multistatus(response(href, size: size, etag: etag))
  }

  private static func response(_ href: String, size: Int, etag: String) -> String {
    "<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:resourcetype/><d:getcontentlength>\(size)</d:getcontentlength><d:getetag>\(etag)</d:getetag></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
  }

  private static func collection(_ href: String) -> String {
    "<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
  }
}

/// Files opened from a server and saved by another app: the changes reach
/// the server only on the user's word, never over someone else's write, and
/// the changed copy is never dropped.
@MainActor
final class RemoteEditsTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var provider: WebDAVProvider!
  var edits: RemoteEdits!
  var server: FakeDAVFile!
  var remote: URL!
  var presented = 0
  var notices: [String] = []
  var uploadsWithoutAsking = false

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    let saved = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/files/me/", user: "me")
    try await servers.save(saved, secret: "secret")
    let root = try XCTUnwrap(saved.rootURL)
    remote = root.appendingPathComponent("report.txt")
    provider = WebDAVProvider(
      clients: servers.webdavClients,
      cache: RemoteCache(root: harness.root.appendingPathComponent("cache")))
    server = FakeDAVFile("hello")
    let file = try XCTUnwrap(server)
    StubURLProtocol.install { file.answer($0) }
    edits = makeEdits()
  }

  override func tearDown() {
    edits.retire()
    harness.tearDown()
  }

  /// The list's id of the first copy of `remote`.
  private var firstCopy: String { RemoteEditStore.key(for: remote) }

  /// A fresh model on the same folder: what a relaunch finds.
  private func makeEdits() -> RemoteEdits {
    let provider = provider
    let edits = RemoteEdits(
      store: RemoteEditStore(root: harness.root.appendingPathComponent("ServerFiles")),
      resolve: { _ in provider },
      uploadsWithoutAsking: { [weak self] in self?.uploadsWithoutAsking ?? false })
    edits.timing = .fast
    edits.present = { [weak self] in self?.presented += 1 }
    edits.notify = { [weak self] in self?.notices.append($0) }
    return edits
  }

  private func requests(_ method: String) -> [StubURLProtocol.Recorded] {
    StubURLProtocol.requests.filter { $0.method == method }
  }

  /// Saves `text` the way most apps do: a new file moved over the old one.
  private func save(_ text: String, to url: URL) throws {
    let fresh = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try Data(text.utf8).write(to: fresh)
    _ = try FileManager.default.replaceItemAt(url, withItemAt: fresh)
  }

  /// What uploads left in the store's folder: snapshots taken for them.
  private func snapshots() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: edits.store.root.path)) ?? []
    return names.filter { $0.hasSuffix(".upload") }
  }

  private func text(at url: URL) -> String? {
    (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
  }

  /// Opens the file, saves `text` into the copy and lets the model see it.
  @discardableResult
  private func openAndSave(_ text: String) async throws -> URL {
    let local = try await edits.localCopy(of: remote)
    try save(text, to: local)
    await edits.check(settled: true)
    return local
  }

  // MARK: Opening

  func testOpeningDownloadsOnceAndReusesTheCopyWhileTheServerHasTheSameVersion() async throws {
    let local = try await edits.localCopy(of: remote)
    XCTAssertEqual(text(at: local), "hello")
    XCTAssertEqual(local.lastPathComponent, "report.txt")
    let again = try await edits.localCopy(of: remote)
    XCTAssertEqual(again, local)
    XCTAssertEqual(requests("GET").count, 1, "the copy on disk is the server's version")
    XCTAssertEqual(edits.items, [])
  }

  /// The editor may still have the old copy open, so the new version does
  /// not take its place.
  func testANewerVersionOpensAsACopyOfItsOwn() async throws {
    let old = try await edits.localCopy(of: remote)
    server.write("newer on the server")
    let new = try await edits.localCopy(of: remote)
    XCTAssertNotEqual(new, old)
    XCTAssertEqual(new.lastPathComponent, "report.txt")
    XCTAssertEqual(text(at: new), "newer on the server")
    XCTAssertEqual(text(at: old), "hello")
    let again = try await edits.localCopy(of: remote)
    XCTAssertEqual(again, new, "the newest copy is reused")
    XCTAssertEqual(requests("GET").count, 2)
  }

  /// The user types into the old version, a colleague writes the file, and
  /// the user opens it again: a save of the old copy must meet the conflict,
  /// not replace the colleague's change.
  func testASaveOfTheOlderCopyNeverReplacesTheNewerVersion() async throws {
    let old = try await edits.localCopy(of: remote)
    server.write("the colleague's change")
    let new = try await edits.localCopy(of: remote)
    try save("typed into the old version", to: old)
    await edits.check(settled: true)
    XCTAssertEqual(edits.items.map(\.local), [old])
    let id = try XCTUnwrap(edits.items.first?.id)
    await edits.upload(id)
    XCTAssertEqual(server.text, "the colleague's change")
    guard case .conflict = edits.items.first?.status else {
      return XCTFail("the user must be asked: \(edits.items)")
    }
    // Opened once more: the copy with the changes, not a fresh download.
    let opened = try await edits.localCopy(of: remote)
    XCTAssertEqual(opened, old)

    // Both copies changed: two rows, and each keeps its own answer.
    try save("typed into the new version", to: new)
    await edits.check(settled: true)
    XCTAssertEqual(Set(edits.items.map(\.local)), [old, new])
    let newID = try XCTUnwrap(edits.items.first { $0.local == new }?.id)
    await edits.upload(newID)
    XCTAssertEqual(server.text, "typed into the new version")
    XCTAssertEqual(edits.items.map(\.local), [old])
  }

  func testOpeningAgainNeverDownloadsOverChangesThatWereNotUploaded() async throws {
    let local = try await openAndSave("my edit")
    server.write("newer on the server")
    presented = 0
    let again = try await edits.localCopy(of: remote)
    XCTAssertEqual(again, local)
    XCTAssertEqual(text(at: local), "my edit")
    XCTAssertEqual(requests("GET").count, 1)
    XCTAssertEqual(edits.items.map(\.status), [.changed])
    XCTAssertEqual(presented, 1, "opening it again says the server lacks the changes")
  }

  func testTwoOpensOfOneFileShareOneDownload() async throws {
    async let first = edits.localCopy(of: remote)
    async let second = edits.localCopy(of: remote)
    let urls = try await [first, second]
    XCTAssertEqual(urls[0], urls[1])
    XCTAssertEqual(requests("GET").count, 1)
  }

  // MARK: Noticing a save

  func testASaveIsListedOnceItHasSettledAndTheUserIsAsked() async throws {
    let local = try await edits.localCopy(of: remote)
    try save("my edit", to: local)
    await edits.check()
    XCTAssertEqual(edits.items, [], "an app may still be writing")
    let listed = await waitUntil { self.edits.items.map(\.status) == [.changed] }
    XCTAssertTrue(listed)
    XCTAssertEqual(presented, 1)
    XCTAssertEqual(requests("PUT").count, 0, "nothing goes up without the user's word")
    XCTAssertEqual(server.text, "hello")
  }

  func testACopyTheUserTookAwayIsNoLongerListed() async throws {
    let local = try await openAndSave("my edit")
    XCTAssertEqual(edits.items.count, 1)
    try FileManager.default.removeItem(at: local)
    await edits.check()
    XCTAssertEqual(edits.items, [], "a copy the user took away is not listed")
  }

  // MARK: Uploading

  func testUploadSendsTheSaveOnlyWhileTheServerHasTheVersionOpened() async throws {
    let local = try await openAndSave("my edit")
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "my edit")
    XCTAssertEqual(requests("PUT").map { $0.headers["if-match"] }, ["\"v1\""])
    XCTAssertEqual(edits.items, [])
    XCTAssertEqual(notices.count, 1)
    XCTAssertEqual(text(at: local), "my edit", "the copy stays for the app that has it open")
    XCTAssertEqual(snapshots(), [], "the snapshot is gone once the upload returns")

    // The copy is now the server's new version: a second save goes up against it.
    try save("second edit", to: local)
    await edits.check(settled: true)
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "second edit")
    XCTAssertEqual(requests("PUT").map { $0.headers["if-match"] }, ["\"v1\"", "\"v2\""])
  }

  func testAFileChangedOnTheServerIsNotReplacedUntilTheUserSaysSo() async throws {
    try await openAndSave("my edit")
    server.write("their edit")
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "their edit")
    XCTAssertEqual(requests("PUT").count, 0)
    guard case .conflict(let found) = edits.items.first?.status else {
      return XCTFail("the user must be told the server's file changed")
    }
    XCTAssertEqual(found.etag, "\"v2\"")

    // Replace: the version the user was shown, and no later one.
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "my edit")
    XCTAssertEqual(requests("PUT").map { $0.headers["if-match"] }, ["\"v2\""])
    XCTAssertEqual(edits.items, [])
  }

  func testReplaceDoesNotOverwriteAWriteMadeAfterTheConflictWasShown() async throws {
    try await openAndSave("my edit")
    server.write("their edit")
    await edits.upload(firstCopy)
    server.write("their second edit")
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "their second edit")
    guard case .conflict(let found) = edits.items.first?.status else {
      return XCTFail("the newer write is a conflict of its own")
    }
    XCTAssertEqual(found.etag, "\"v3\"")
  }

  /// Not every server checks `If-Match`: Ocelot looks at the file itself.
  func testReplaceNeedsNoHelpOfTheServerToSpareALaterWrite() async throws {
    server.ignoreConditions()
    try await openAndSave("my edit")
    server.write("their edit")
    await edits.upload(firstCopy)
    server.write("their second edit")
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "their second edit")
    XCTAssertEqual(requests("PUT").count, 0)
    guard case .conflict(let found) = edits.items.first?.status else {
      return XCTFail("the newer write is a conflict of its own")
    }
    XCTAssertEqual(found.etag, "\"v3\"")
    // Shown now, and nothing newer came: the user's word counts.
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "my edit")
    XCTAssertEqual(edits.items, [])
  }

  func testAFilePutBackBySomeoneElseIsNotReplacedByAServerThatIgnoresConditions() async throws {
    server.ignoreConditions()
    try await openAndSave("my edit")
    server.delete()
    await edits.upload(firstCopy)
    XCTAssertEqual(edits.items.map(\.status), [.gone])
    server.write("put back by them")
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "put back by them")
    guard case .conflict = edits.items.first?.status else {
      return XCTFail("the file is there again: a conflict")
    }
  }

  /// Somebody writes as many bytes right after the upload: the next save
  /// must meet that write, not take it for its own.
  func testAWriteRightAfterTheUploadIsNotTakenForTheUpload() async throws {
    server.nameTheWrittenVersion()
    let local = try await openAndSave("my edit")
    let file = try XCTUnwrap(server)
    StubURLProtocol.install { request in
      let reply = file.answer(request)
      if request.method == "PUT" { file.write("MY EDIT") }
      return reply
    }
    await edits.upload(firstCopy)
    XCTAssertEqual(edits.items, [], "the upload itself went well")
    StubURLProtocol.install { file.answer($0) }

    try save("my second edit", to: local)
    await edits.check(settled: true)
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "MY EDIT")
    guard case .conflict = edits.items.first?.status else {
      return XCTFail("their write is a conflict")
    }
  }

  func testUploadAsCopyKeepsBothVersions() async throws {
    let local = try await openAndSave("my edit")
    server.write("their edit")
    await edits.upload(firstCopy)
    await edits.uploadAsCopy(firstCopy)
    XCTAssertEqual(server.text, "their edit")
    let put = try XCTUnwrap(requests("PUT").first)
    XCTAssertEqual(put.path, "/dav/files/me/report 2.txt")
    XCTAssertEqual(put.headers["if-none-match"], "*")
    XCTAssertEqual(put.body, Data("my edit".utf8))
    XCTAssertEqual(edits.items, [])
    XCTAssertEqual(text(at: local), "my edit")
    XCTAssertEqual(snapshots(), [], "the snapshot is gone once the upload returns")
  }

  func testAFileGoneFromTheServerIsPutBackOnlyAsANewFile() async throws {
    try await openAndSave("my edit")
    server.delete()
    await edits.upload(firstCopy)
    XCTAssertEqual(edits.items.map(\.status), [.gone])
    XCTAssertEqual(requests("PUT").count, 0)
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "my edit")
    XCTAssertEqual(requests("PUT").map { $0.headers["if-none-match"] }, ["*"])
    XCTAssertEqual(edits.items, [])
  }

  /// The check just before the upload passes, and the server's file is
  /// written in the moment between: the condition on the PUT catches it.
  func testAWriteBetweenTheCheckAndTheUploadIsCaughtByTheServer() async throws {
    try await openAndSave("my edit")
    let file = try XCTUnwrap(server)
    StubURLProtocol.install { request in
      if request.method == "PUT" { file.write("their edit") }
      return file.answer(request)
    }
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "their edit")
    guard case .conflict = edits.items.first?.status else {
      return XCTFail("a refused upload is a conflict, not a failure")
    }
  }

  func testAFailedUploadKeepsTheCopyAndSaysWhy() async throws {
    let local = try await openAndSave("my edit")
    let file = try XCTUnwrap(server)
    StubURLProtocol.install { request in
      request.method == "PUT" ? StubURLProtocol.Reply(507) : file.answer(request)
    }
    await edits.upload(firstCopy)
    guard case .failed(let reason) = edits.items.first?.status else {
      return XCTFail("the user must learn the upload failed")
    }
    XCTAssertTrue(reason.contains("507"), reason)
    XCTAssertEqual(text(at: local), "my edit")
    XCTAssertEqual(server.text, "hello")
    // Try Again takes its snapshot at the same path: one removed later would
    // take that one away while it is being sent.
    XCTAssertEqual(snapshots(), [], "the snapshot is gone once the upload returns")

    StubURLProtocol.install { file.answer($0) }
    await edits.upload(firstCopy)  // Try Again
    XCTAssertEqual(server.text, "my edit")
    XCTAssertEqual(edits.items, [])
  }

  func testASaveMadeDuringTheUploadIsListedAgain() async throws {
    let local = try await openAndSave("my edit")
    let file = try XCTUnwrap(server)
    StubURLProtocol.install { request in
      if request.method == "PUT" {
        try? Data("typed during the upload".utf8).write(to: local)
      }
      return file.answer(request)
    }
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "my edit", "one whole save went up")
    let listed = await waitUntil { self.edits.items.map(\.status) == [.changed] }
    XCTAssertTrue(listed, "the later save still waits")
  }

  func testWithTheSettingOnASaveGoesUpByItselfAndAConflictStillAsks() async throws {
    uploadsWithoutAsking = true
    let local = try await edits.localCopy(of: remote)
    try save("my edit", to: local)
    await edits.check()
    let uploaded = await waitUntil { self.server.text == "my edit" && self.edits.items.isEmpty }
    XCTAssertTrue(uploaded)
    XCTAssertEqual(presented, 0, "nothing to ask")

    server.write("their edit")
    try save("second edit", to: local)
    await edits.check()
    let asked = await waitUntil {
      if case .conflict = self.edits.items.first?.status { return true }
      return false
    }
    XCTAssertTrue(asked)
    XCTAssertEqual(server.text, "their edit")
    XCTAssertEqual(presented, 1)
  }

  /// `If-Match` never accepts a weak ETag: sending one would refuse every upload.
  func testAWeakETagIsComparedButNeverSentAsACondition() async throws {
    let local = try harness.file("edit.txt", bytes: 3)
    try await provider.store(
      local, at: remote, when: .unchanged(RemoteVersion(etag: "W/\"v1\"")))
    XCTAssertEqual(requests("PUT").map { $0.headers["if-match"] }, [nil])
    XCTAssertEqual(requests("PUT").map { $0.headers["if-none-match"] }, [nil])
  }

  func testAFolderIsNotAFileToOpen() async throws {
    let folder = remote.deletingLastPathComponent()
    do {
      _ = try await provider.version(of: folder)
      XCTFail("a folder has no version to edit against")
    } catch RemoteError.notFound {
    }
  }

  // MARK: Letting go, quitting, relaunching

  func testDiscardMovesTheCopyToTheTrashAndTheNextOpenDownloads() async throws {
    try await openAndSave("my edit")
    await edits.discard(firstCopy)
    XCTAssertEqual(edits.items, [])
    XCTAssertEqual(server.text, "hello")
    let key = RemoteEditStore.key(for: remote)
    XCTAssertEqual(
      text(at: harness.trash.appendingPathComponent(key).appendingPathComponent("report.txt")),
      "my edit")
    let local = try await edits.localCopy(of: remote)
    XCTAssertEqual(text(at: local), "hello")
  }

  /// Quit asks about a running operation first, then about the changes;
  /// the first answer "stay" ends the quit and nothing more is asked.
  func testQuitAsksEachQuestionUntilOneKeepsTheAppOpen() async throws {
    try await openAndSave("my edit")
    let operations = harness.operations
    var reviews = 0
    func pending() -> [QuitQuestions.Question] {
      QuitQuestions.pending(operations: operations, edits: edits) { reviews += 1 }
    }
    XCTAssertEqual(pending().map(\.title), ["Quit before the changes are uploaded?"])
    operations.isRunning = true
    defer { operations.isRunning = false }
    let both = pending()
    XCTAssertEqual(
      both.map(\.title),
      ["Quit before the operation finishes?", "Quit before the changes are uploaded?"])

    var asked = 0
    let staysAtOnce = QuitQuestions.quits(both) { _ in
      asked += 1
      return false
    }
    XCTAssertFalse(staysAtOnce)
    XCTAssertEqual(asked, 1, "the changes are not asked about")
    XCTAssertEqual(reviews, 0)

    asked = 0
    let staysForTheChanges = QuitQuestions.quits(both) { _ in
      asked += 1
      return asked == 1
    }
    XCTAssertFalse(staysForTheChanges)
    XCTAssertEqual(asked, 2)
    XCTAssertEqual(reviews, 1, "staying for the changes shows them")

    XCTAssertTrue(QuitQuestions.quits(both) { _ in true })
    XCTAssertTrue(QuitQuestions.quits([]) { _ in false }, "nothing to ask, nothing in the way")
  }

  func testQuittingWarnsOnlyWhileChangesAreNotOnTheServer() async throws {
    XCTAssertNil(edits.quitWarning)
    try await openAndSave("my edit")
    XCTAssertNotNil(edits.quitWarning)
    await edits.upload(firstCopy)
    XCTAssertNil(edits.quitWarning)
  }

  func testARelaunchListsChangesThatWereNeverUploadedHoweverOld() async throws {
    let local = try await openAndSave("my edit")
    edits.retire()
    edits = makeEdits()
    presented = 0
    await edits.start()
    XCTAssertEqual(edits.items.map(\.status), [.changed])
    XCTAssertEqual(presented, 1)
    XCTAssertEqual(text(at: local), "my edit")
  }

  // MARK: The pane

  func testOpenTakesTheCopyThatIsKeptAndQuickLookAPlainDownload() async throws {
    let pane = PaneModel(
      providers: ProviderRegistry([LocalFileSystemProvider(), provider]),
      undo: harness.undo, operations: harness.operations, startURL: harness.root)
    pane.remoteEdits = edits
    let opened = try await pane.localURLs(for: [remote], editing: true, retry: {})
    XCTAssertEqual(opened, [edits.store.fileURL(for: remote)])
    let looked = try await pane.localURLs(for: [remote], retry: {})
    XCTAssertEqual(looked?.first?.path.contains("/cache/"), true)
    pane.retire()
  }

  func testAServerThatIgnoresConditionsIsStillCheckedBeforeTheUpload() async throws {
    server.ignoreConditions()
    try await openAndSave("my edit")
    server.write("their edit")
    await edits.upload(firstCopy)
    XCTAssertEqual(server.text, "their edit", "the version is read before anything is sent")
    XCTAssertEqual(requests("PUT").count, 0)
  }
}
