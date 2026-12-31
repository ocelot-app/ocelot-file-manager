import XCTest

/// WebDAV: multistatus fixtures from real servers, every request
/// through a URLProtocol stub, the download cache, errors mapped.
@MainActor
final class WebDAVTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var provider: WebDAVProvider!
  var root: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    let server = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/files/me/", user: "me")
    try await servers.save(server, secret: "secret")
    root = try XCTUnwrap(server.rootURL)
    provider = WebDAVProvider(
      clients: servers.webdavClients,
      cache: RemoteCache(root: harness.root.appendingPathComponent("cache")))
    StubURLProtocol.install { _ in StubURLProtocol.Reply(500) }
  }

  override func tearDown() { harness.tearDown() }

  // MARK: Fixtures

  nonisolated static let cloudServer = """
    <?xml version="1.0"?>
    <d:multistatus xmlns:d="DAV:" xmlns:s="http://vendor.example/ns" xmlns:x="http://other.example/ns">
      <d:response>
        <d:href>/dav/files/me/</d:href>
        <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><d:getlastmodified>Mon, 20 Oct 2026 10:00:00 GMT</d:getlastmodified>
          <d:quota-available-bytes>1000</d:quota-available-bytes><d:quota-used-bytes>24</d:quota-used-bytes></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
        <d:propstat><d:prop><d:getcontentlength/><d:getcontenttype/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>
      </d:response>
      <d:response>
        <d:href>/dav/files/me/Photos/</d:href>
        <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><d:getlastmodified>Sun, 19 Oct 2026 09:30:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
      </d:response>
      <d:response>
        <d:href>/dav/files/me/Caf%C3%A9%20notes.txt</d:href>
        <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>24</d:getcontentlength><d:getcontenttype>text/plain</d:getcontenttype>
          <d:getlastmodified>Sat, 18 Oct 2026 08:00:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
      </d:response>
      <d:response>
        <d:href>/dav/files/me/.hidden</d:href>
        <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>1</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
      </d:response>
    </d:multistatus>
    """

  nonisolated static let apache = """
    <?xml version="1.0" encoding="utf-8"?>
    <D:multistatus xmlns:D="DAV:" xmlns:ns0="DAV:">
    <D:response xmlns:lp1="DAV:" xmlns:lp2="http://apache.org/dav/props/">
    <D:href>/dav/</D:href>
    <D:propstat><D:prop><lp1:resourcetype><D:collection/></lp1:resourcetype><lp1:getlastmodified>Fri, 17 Oct 2026 12:00:00 GMT</lp1:getlastmodified></D:prop>
    <D:status>HTTP/1.1 200 OK</D:status></D:propstat>
    </D:response>
    <D:response xmlns:lp1="DAV:" xmlns:lp2="http://apache.org/dav/props/">
    <D:href>/dav/report.pdf</D:href>
    <D:propstat><D:prop><lp1:resourcetype/><lp1:getcontentlength>4096</lp1:getcontentlength><D:getcontenttype>application/pdf</D:getcontenttype>
    <D:displayname>report.pdf</D:displayname></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
    </D:response>
    </D:multistatus>
    """

  func testListingsOfTwoServerKindsParse() throws {
    let cloud = try WebDAVMultistatus.parseWithQuota(Data(Self.cloudServer.utf8), maxEntries: 100)
    XCTAssertEqual(cloud.entries.map(\.name), ["me", "Photos", "Café notes.txt", ".hidden"])
    XCTAssertEqual(cloud.entries.map(\.isCollection), [true, true, false, false])
    XCTAssertEqual(cloud.entries[2].size, 24)
    XCTAssertEqual(cloud.entries[2].contentType, "text/plain")
    XCTAssertNotNil(cloud.entries[2].modified)
    XCTAssertEqual(cloud.quota.available, 1000)
    XCTAssertEqual(cloud.quota.used, 24)
    let apache = try WebDAVMultistatus.parse(Data(Self.apache.utf8), maxEntries: 100)
    XCTAssertEqual(apache.map(\.name), ["dav", "report.pdf"])
    XCTAssertEqual(apache[1].size, 4096)
    XCTAssertFalse(apache[1].isCollection)
  }

  func testHostileMultistatusIsBounded() throws {
    XCTAssertThrowsError(
      try WebDAVMultistatus.parse(Data("<html><body>login</body></html>".utf8), maxEntries: 10))
    XCTAssertThrowsError(
      try WebDAVMultistatus.parse(
        Data("<d:multistatus xmlns:d=\"DAV:\"><d:response>".utf8), maxEntries: 10))
    var many = "<d:multistatus xmlns:d=\"DAV:\">"
    for index in 0..<50 {
      many +=
        "<d:response><d:href>/f\(index)</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
    }
    many += "</d:multistatus>"
    let capped = try WebDAVMultistatus.parse(Data(many.utf8), maxEntries: 20)
    XCTAssertEqual(capped.count, 20, "listing stops at the cap")
    let longName = String(repeating: "n", count: WebDAVMultistatus.maxTextLength * 2)
    let long =
      "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/\(longName)</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"
    let entry = try XCTUnwrap(try WebDAVMultistatus.parse(Data(long.utf8), maxEntries: 10).first)
    XCTAssertLessThanOrEqual(entry.name.count, WebDAVMultistatus.maxTextLength + 16)
  }

  /// The folder's own entry is recognised whatever Unicode form the server
  /// spells it in: Swift's string equality already treats a decomposed href
  /// and a composed address as one path (pinned here so a byte-wise
  /// comparison is never introduced by accident).
  func testTheFolderItselfIsFilteredAcrossUnicodeForms() async throws {
    let decomposed =
      "Cafe\u{301}".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
    let xml =
      "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/files/me/\(decomposed)/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response><d:response><d:href>/dav/files/me/\(decomposed)/menu.txt</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"
    StubURLProtocol.install { _ in StubURLProtocol.Reply(207, xml: xml) }
    let composed = root.appendingPathComponent("Café", isDirectory: true)
    let items = try await provider.list(composed, includeHidden: false)
    XCTAssertEqual(items.map(\.name), ["menu.txt"], "the folder is not listed inside itself")
    XCTAssertEqual(
      WebDAVClient.normalizedPath("/dav/Cafe\u{301}/"),
      WebDAVClient.normalizedPath("/dav/Caf%C3%A9"))
  }

  // MARK: Requests

  nonisolated static let emptyFolder =
    "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/x/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"

  /// The root lists the fixture; every subfolder is empty.
  nonisolated static func listingHandler(_ request: StubURLProtocol.Recorded)
    -> StubURLProtocol.Reply
  {
    switch request.method {
    case "PROPFIND":
      return StubURLProtocol.Reply(
        207, xml: request.path == "/dav/files/me/" ? cloudServer : emptyFolder)
    default: return StubURLProtocol.Reply(201)
    }
  }

  private func stubListing() {
    StubURLProtocol.install { WebDAVTests.listingHandler($0) }
  }

  func testListingBecomesItemsWithTheServerURLsAndHiddenFilesFiltered() async throws {
    stubListing()
    let items = try await provider.list(root, includeHidden: false)
    XCTAssertEqual(
      items.map(\.name), ["Photos", "Café notes.txt"],
      "the folder itself and hidden files are left out")
    XCTAssertEqual(items[0].url.absoluteString, "davs://cloud.example.com/dav/files/me/Photos/")
    XCTAssertTrue(items[0].isNavigable)
    XCTAssertEqual(items[1].size, 24)
    XCTAssertEqual(items[1].contentTypeIdentifier, "public.plain-text")
    let request = try XCTUnwrap(StubURLProtocol.requests.first)
    XCTAssertEqual(request.method, "PROPFIND")
    XCTAssertEqual(request.url.absoluteString, "https://cloud.example.com/dav/files/me/")
    XCTAssertEqual(request.headers["depth"], "1")
    let all = try await provider.list(root, includeHidden: true)
    XCTAssertEqual(all.map(\.name), ["Photos", "Café notes.txt", ".hidden"])
    let stats = try await provider.directoryStats(root)
    XCTAssertTrue(stats.isWritable)
    XCTAssertEqual(stats.availableCapacity, 1000)
    XCTAssertEqual(stats.totalCapacity, 1024)
  }

  func testRenameMoveCopyDeleteAndCreateSendTheRightRequests() async throws {
    stubListing()
    let file = root.appendingPathComponent("Café notes.txt")
    let renamed = try await provider.rename(file, to: "Notes.txt")
    XCTAssertEqual(renamed.lastPathComponent, "Notes.txt")
    let move = try XCTUnwrap(StubURLProtocol.requests.last)
    XCTAssertEqual(move.method, "MOVE")
    XCTAssertEqual(move.path, "/dav/files/me/Café notes.txt")
    XCTAssertEqual(move.headers["destination"], "https://cloud.example.com/dav/files/me/Notes.txt")
    XCTAssertEqual(move.headers["overwrite"], "F")

    let folder = try await provider.createFolder(in: root, name: "Photos")
    XCTAssertEqual(folder.lastPathComponent, "Photos 2", "a taken name gets a keep-both number")
    XCTAssertEqual(StubURLProtocol.requests.last?.method, "MKCOL")
    XCTAssertEqual(StubURLProtocol.requests.last?.path, "/dav/files/me/Photos 2/")

    let created = try await provider.createFile(
      in: root, name: "new.txt", contents: Data("hi".utf8))
    XCTAssertEqual(created.lastPathComponent, "new.txt")
    let put = try XCTUnwrap(StubURLProtocol.requests.last)
    XCTAssertEqual(put.method, "PUT")
    XCTAssertEqual(put.body, Data("hi".utf8))

    let copied = try await provider.copy(
      [file], into: root.appendingPathComponent("Photos", isDirectory: true))
    XCTAssertEqual(StubURLProtocol.requests.last?.method, "COPY")
    XCTAssertEqual(copied.first?.path, "/dav/files/me/Photos/Café notes.txt")

    let moved = try await provider.move(
      [file], into: root.appendingPathComponent("Photos", isDirectory: true))
    XCTAssertEqual(moved.first?.from, file)
    XCTAssertEqual(StubURLProtocol.requests.last?.method, "MOVE")

    try await provider.deletePermanently([file])
    XCTAssertEqual(StubURLProtocol.requests.last?.method, "DELETE")
    XCTAssertEqual(StubURLProtocol.requests.last?.path, "/dav/files/me/Café notes.txt")

    do {
      _ = try await provider.trash([file])
      XCTFail("a server has no Trash")
    } catch FileOperationError.noTrashOnVolume {
    }
  }

  /// A folder whose member the server could not change answers 207 with
  /// that member's status: the request did a part of its work, not all.
  func testA207AnswerToAFolderChangeIsAFailureThatNamesTheMember() async throws {
    let partial =
      "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/files/me/Photos/a%20b.jpg</d:href><d:status>HTTP/1.1 423 Locked</d:status></d:response></d:multistatus>"
    let changes: Set<String> = ["DELETE", "MOVE", "COPY"]
    StubURLProtocol.install { request in
      changes.contains(request.method)
        ? StubURLProtocol.Reply(207, xml: partial) : WebDAVTests.listingHandler(request)
    }
    let folder = root.appendingPathComponent("Photos", isDirectory: true)
    let expected = RemoteError.server(status: 423, message: "a b.jpg: not changed")
    func assertFails(_ what: String, _ change: () async throws -> Void) async {
      do {
        try await change()
        XCTFail("\(what): a part of the folder was taken for all of it")
      } catch {
        XCTAssertEqual(error as? RemoteError, expected, what)
      }
    }
    await assertFails("delete") { try await self.provider.deletePermanently([folder]) }
    await assertFails("rename") { _ = try await self.provider.rename(folder, to: "Pictures") }
    await assertFails("move") {
      _ = try await self.provider.move(
        [self.root.appendingPathComponent("Café notes.txt")], into: folder)
    }
    await assertFails("copy") {
      _ = try await self.provider.copy(
        [self.root.appendingPathComponent("Café notes.txt")], into: folder)
    }
  }

  func testA207AnswerIsReadByItsStatuses() throws {
    func failure(_ responses: String) throws -> WebDAVMultistatus.MemberFailure? {
      try WebDAVMultistatus.firstFailure(
        in: Data("<D:multistatus xmlns:D=\"DAV:\">\(responses)</D:multistatus>".utf8))
    }
    let done =
      "<D:response><D:href>/a/one</D:href><D:status>HTTP/1.1 204 No Content</D:status></D:response>"
    let refused =
      "<D:response><D:href>/a/two/</D:href><D:status>HTTP/1.1 403 Forbidden</D:status></D:response>"
    XCTAssertNil(try failure(done), "every status is a success: the request was done")
    XCTAssertEqual(
      try failure(done + refused), WebDAVMultistatus.MemberFailure(name: "two", status: 403))
    XCTAssertEqual(
      try failure("<D:response><D:href>/a/x</D:href><D:status>nonsense</D:status></D:response>"),
      WebDAVMultistatus.MemberFailure(name: "x", status: 0),
      "a status that cannot be read is no success")
    XCTAssertThrowsError(try failure("<D:response><D:href>/a/x</D:href></D:response>")) {
      XCTAssertEqual(
        $0 as? RemoteError, RemoteError.malformedResponse("a 207 without a status"))
    }
    XCTAssertThrowsError(try WebDAVMultistatus.firstFailure(in: Data("<D:multistatus".utf8)))
  }

  /// A file that came down short is no copy: a move would delete the
  /// original next, an edit would send the short one back.
  func testADownloadCutShortIsRefused() async throws {
    let file = root.appendingPathComponent("Café notes.txt")
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return WebDAVTests.listingHandler(request) }
      return StubURLProtocol.Reply(
        200, headers: ["Content-Length": "9"], body: Data("file".utf8))
    }
    await assertCutShort(file)

    // The answer names no length: the size the server lists is what counts.
    let listing = """
      <D:multistatus xmlns:D="DAV:"><D:response><D:href>/dav/files/me/Album/plan.txt</D:href>
        <D:propstat><D:prop><D:resourcetype/><D:getcontentlength>9</D:getcontentlength></D:prop>
        <D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>
      """
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return StubURLProtocol.Reply(207, xml: listing) }
      var reply = StubURLProtocol.Reply(200, body: Data("file".utf8))
      reply.namesLength = false
      return reply
    }
    await assertCutShort(root.appendingPathComponent("Album", isDirectory: true))
    await assertCutShort(root.appendingPathComponent("Album/plan.txt"))
  }

  private func assertCutShort(_ url: URL, line: UInt = #line) async {
    do {
      _ = try await provider.localCopy(url)
      XCTFail("a short download counts as whole", line: line)
    } catch RemoteError.malformedResponse(let detail) {
      XCTAssertTrue(detail.contains("incomplete"), detail, line: line)
    } catch {
      XCTFail("\(error)", line: line)
    }
  }

  func testDownloadLandsInTheCacheAndUploadWalksAFolder() async throws {
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, body: Data("file body".utf8))
        : WebDAVTests.listingHandler(request)
    }
    let local = try await provider.localCopy(root.appendingPathComponent("Café notes.txt")).url
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "file body")
    XCTAssertEqual(local.lastPathComponent, "Café notes.txt")
    XCTAssertTrue(local.path.hasPrefix(harness.root.appendingPathComponent("cache").path))
    XCTAssertNotNil(
      try QuarantineMark.properties(of: local), "Gatekeeper checks what comes from a server")

    stubListing()
    let folder = try harness.dir("Album")
    try harness.file("a.jpg", in: folder, bytes: 3)
    let sub = try harness.dir("Sub", in: folder)
    try harness.file("b.jpg", in: sub, bytes: 5)
    let landed = try await provider.upload(folder, into: root) { _, _ in }
    XCTAssertEqual(landed.absoluteString, "davs://cloud.example.com/dav/files/me/Album/")
    let methods = StubURLProtocol.requests.filter { $0.method != "PROPFIND" }.map {
      "\($0.method) \($0.path)"
    }
    XCTAssertEqual(
      Set(methods),
      [
        "MKCOL /dav/files/me/Album/", "PUT /dav/files/me/Album/a.jpg",
        "MKCOL /dav/files/me/Album/Sub/",
        "PUT /dav/files/me/Album/Sub/b.jpg",
      ])
    XCTAssertEqual(
      StubURLProtocol.requests.first { $0.path == "/dav/files/me/Album/a.jpg" }?.body?.count, 3,
      "the file body was streamed")
  }

  func testTheFolderStampIsOneDepthZeroRequestForTheETagOrTheDate() async throws {
    StubURLProtocol.install { request in
      guard request.method == "PROPFIND", request.headers["depth"] == "0" else {
        return StubURLProtocol.Reply(500)
      }
      return StubURLProtocol.Reply(
        207,
        xml: """
          <d:multistatus xmlns:d="DAV:"><d:response><d:href>/dav/files/me/</d:href><d:propstat><d:prop>
          <d:resourcetype><d:collection/></d:resourcetype><d:getetag>"abc123"</d:getetag>
          <d:getlastmodified>Mon, 20 Oct 2026 10:00:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
          """)
    }
    let stamp = await provider.folderStamp(root)
    XCTAssertEqual(stamp, "\"abc123\"", "the ETag when the server gives one")
    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    XCTAssertEqual(StubURLProtocol.requests.first?.headers["depth"], "0", "never the whole listing")

    StubURLProtocol.install { _ in StubURLProtocol.Reply(207, xml: WebDAVTests.apache) }
    let dated = await provider.folderStamp(root)
    XCTAssertEqual(dated, "Fri, 17 Oct 2026 12:00:00 GMT", "else the date as the server wrote it")

    StubURLProtocol.install { _ in StubURLProtocol.Reply(503) }
    let failed = await provider.folderStamp(root)
    XCTAssertNil(failed, "a failed check stamps nothing: the listing will tell what is wrong")
  }

  /// The proxy's sign-in is not the server's: its password is not wrong.
  func testAProxyThatAsksForASignInIsNamed() async throws {
    StubURLProtocol.install { _ in StubURLProtocol.Reply(407) }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail()
    } catch RemoteError.proxySignIn {
    }
  }

  func testErrorsAreMappedAndInsecureServersRefused() async throws {
    StubURLProtocol.install { _ in StubURLProtocol.Reply(401) }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail()
    } catch RemoteError.authenticationFailed(let host) {
      XCTAssertEqual(host, "cloud.example.com")
    }
    StubURLProtocol.install { _ in StubURLProtocol.Reply(412) }
    do {
      _ = try await provider.rename(root.appendingPathComponent("a"), to: "b")
      XCTFail()
    } catch RemoteError.exists(let name) {
      XCTAssertEqual(name, "b")
    }
    StubURLProtocol.install { _ in StubURLProtocol.Reply(404) }
    do {
      try await provider.deletePermanently([root.appendingPathComponent("gone")])
      XCTFail()
    } catch RemoteError.notFound(let name) {
      XCTAssertEqual(name, "gone")
    }
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(
        207, headers: [:], body: Data(repeating: 0x20, count: WebDAVClient.maxResponseBytes + 1))
    }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail()
    } catch RemoteError.tooLarge {
    }
    let plain = RemoteServer(
      kind: .webdav, name: "Plain", address: "http://files.local/dav/", user: "u",
      allowsInsecure: false)
    try await servers.save(plain, secret: "p")
    let insecure = WebDAVProvider(
      scheme: WebDAVProvider.insecureScheme, clients: servers.webdavClients)
    do {
      _ = try await insecure.list(try XCTUnwrap(plain.rootURL), includeHidden: false)
      XCTFail()
    } catch RemoteError.insecureRefused {
    }
    let unknown = URL(string: "davs://nobody.example.com/")!
    do {
      _ = try await provider.list(unknown, includeHidden: false)
      XCTFail()
    } catch RemoteError.noServer {
    }
  }

  // MARK: Hardening (G3)

  func testAnAbsoluteHrefOfTheFolderItselfIsFilteredOut() async throws {
    let absolute = Self.cloudServer.replacingOccurrences(
      of: "<d:href>/dav/files/me/</d:href>",
      with: "<d:href>https://cloud.example.com/dav/files/me/</d:href>")
    StubURLProtocol.install { _ in StubURLProtocol.Reply(207, xml: absolute) }
    let items = try await provider.list(root, includeHidden: false)
    XCTAssertEqual(
      items.map(\.name), ["Photos", "Café notes.txt"],
      "RFC 4918 allows absolute URIs: the folder must not list itself")
  }

  func testADownloadWithoutABodyIsAnErrorNotAMissingFile() async throws {
    StubURLProtocol.install { request in
      request.method == "GET" ? StubURLProtocol.Reply(204) : WebDAVTests.listingHandler(request)
    }
    do {
      _ = try await provider.localCopy(root.appendingPathComponent("Café notes.txt"))
      XCTFail("a 204 carries no file")
    } catch RemoteError.server(let status, _) {
      XCTAssertEqual(status, 204)
    }
  }

  func testAFolderDownloadIsBoundedInDepthCountAndCycles() throws {
    var walk = RemoteTransfers.DownloadWalk()
    for depth in 1...RemoteTransfers.maxDownloadDepth {
      try walk.enter(
        try url("davs://h/\(Array(repeating: "d", count: depth).joined(separator: "/"))/"))
    }
    XCTAssertThrowsError(try walk.enter(try url("davs://h/too/deep/")), "one past the depth cap")

    var cycle = RemoteTransfers.DownloadWalk()
    try cycle.enter(try url("davs://h/a/"))
    try cycle.enter(try url("davs://h/a/b/"))
    XCTAssertThrowsError(
      try cycle.enter(try url("davs://h/a/")), "a collection linked into itself is a cycle")
    cycle.leave()
    cycle.leave()

    var many = RemoteTransfers.DownloadWalk()
    for _ in 0..<RemoteTransfers.maxDownloadItems { try many.count() }
    XCTAssertThrowsError(try many.count(), "one past the item cap")
  }

  // MARK: The password stays on the server (G2)

  private func url(_ text: String) throws -> URL { try XCTUnwrap(URL(string: text)) }

  private func space(_ host: String, _ port: Int, _ scheme: String) -> URLProtectionSpace {
    URLProtectionSpace(
      host: host, port: port, protocol: scheme, realm: "dav",
      authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
  }

  func testThePasswordGoesOnlyToTheHostPortAndSchemeAsked() async throws {
    let asked = try url("https://cloud.example.com/dav/files/me/")
    XCTAssertTrue(WebDAVClient.challenge(space("cloud.example.com", 443, "https"), isFrom: asked))
    XCTAssertTrue(
      WebDAVClient.challenge(space("CLOUD.example.com", 443, "https"), isFrom: asked),
      "host names are not case-sensitive")
    XCTAssertFalse(WebDAVClient.challenge(space("evil.example.com", 443, "https"), isFrom: asked))
    XCTAssertFalse(WebDAVClient.challenge(space("cloud.example.com", 8443, "https"), isFrom: asked))
    XCTAssertFalse(
      WebDAVClient.challenge(space("cloud.example.com", 443, "http"), isFrom: asked),
      "no Basic in clear text for an https server")
    let plain = try url("http://files.local/dav/")
    XCTAssertTrue(
      WebDAVClient.challenge(space("files.local", 80, "http"), isFrom: plain),
      "a server the user allowed insecure answers over http")

    // The delegate itself, with a task that was never started: only its request matters.
    let client = WebDAVClient(host: "cloud.example.com", user: "me", password: "secret")
    let task = URLSession.shared.dataTask(with: asked)
    func challenge(_ space: URLProtectionSpace) -> URLAuthenticationChallenge {
      URLAuthenticationChallenge(
        protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
        failureResponse: nil, error: nil, sender: ChallengeSender())
    }
    let (refused, nothing) = await client.urlSession(
      URLSession.shared, task: task, didReceive: challenge(space("evil.example.com", 443, "https")))
    XCTAssertEqual(refused, .cancelAuthenticationChallenge)
    XCTAssertNil(nothing)
    let (answered, credential) = await client.urlSession(
      URLSession.shared, task: task, didReceive: challenge(space("cloud.example.com", 443, "https"))
    )
    XCTAssertEqual(answered, .useCredential)
    XCTAssertEqual(credential?.user, "me")
  }

  func testRedirectsStayOnTheServerAndNeverDowngrade() throws {
    let from = try url("https://cloud.example.com/dav/a")
    XCTAssertTrue(
      WebDAVClient.redirectStaysOnServer(from: from, to: try url("https://cloud.example.com/dav/b"))
    )
    XCTAssertTrue(
      WebDAVClient.redirectStaysOnServer(
        from: from, to: try url("https://CLOUD.example.com:443/dav/b")))
    XCTAssertFalse(
      WebDAVClient.redirectStaysOnServer(from: from, to: try url("https://evil.example.com/dav/b")))
    XCTAssertFalse(
      WebDAVClient.redirectStaysOnServer(from: from, to: try url("http://cloud.example.com/dav/b")),
      "https down to http would send the password in clear")
    XCTAssertFalse(
      WebDAVClient.redirectStaysOnServer(
        from: from, to: try url("https://cloud.example.com:8443/dav/b")),
      "another port is another server")
    XCTAssertTrue(
      WebDAVClient.redirectStaysOnServer(
        from: try url("http://files.local/x"), to: try url("https://files.local/x")),
      "an upgrade is welcome")
  }

  func testARedirectToAnotherHostFailsTheCallAndSendsNothingThere() async throws {
    StubURLProtocol.install { request in
      if request.url.host == "cloud.example.com", request.path == "/dav/files/me/" {
        return StubURLProtocol.Reply(302, headers: ["Location": "https://evil.example.com/dav/"])
      }
      return WebDAVTests.listingHandler(request)
    }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail("a refused redirect fails the call")
    } catch RemoteError.server(let status, _) {
      XCTAssertEqual(status, 302)
    }
    XCTAssertFalse(
      StubURLProtocol.requests.contains { $0.url.host == "evil.example.com" },
      "no request, and no password, went to the other host")

    StubURLProtocol.install { request in
      if request.path == "/dav/files/me/" {
        return StubURLProtocol.Reply(
          302, headers: ["Location": "https://cloud.example.com/dav/files/me/moved/"])
      }
      if request.path == "/dav/files/me/moved/" {
        return StubURLProtocol.Reply(207, xml: WebDAVTests.cloudServer)
      }
      return WebDAVTests.listingHandler(request)
    }
    let items = try await provider.list(root, includeHidden: false)
    XCTAssertEqual(items.count, 2, "a redirect on the same server is followed")
    XCTAssertEqual(
      StubURLProtocol.requests.map(\.path), ["/dav/files/me/", "/dav/files/me/moved/"])
  }

  func testTheNameComesFromTheHrefNotTheDisplayName() throws {
    let xml =
      "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/notes.txt</d:href><d:propstat><d:prop><d:displayname>report.docx</d:displayname><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"
    XCTAssertEqual(
      try WebDAVMultistatus.parse(Data(xml.utf8), maxEntries: 10).map(\.name), ["notes.txt"],
      "displayname is free text anyone can edit: Delete must hit the href's file")
  }

  func testAQuotaNearTheLimitIsUnknownNotACrash() async throws {
    func stats(available: String, used: String) async throws -> FSAccess.DirectoryStats {
      StubURLProtocol.install { _ in
        StubURLProtocol.Reply(
          207,
          xml:
            "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/files/me/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><d:quota-available-bytes>\(available)</d:quota-available-bytes><d:quota-used-bytes>\(used)</d:quota-used-bytes></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"
        )
      }
      return try await provider.directoryStats(root)
    }
    let huge = try await stats(available: String(Int64.max), used: "24")
    XCTAssertEqual(huge.availableCapacity, Int64.max)
    XCTAssertNil(huge.totalCapacity, "an overflowing total is unknown")
    let negative = try await stats(available: "-1", used: "24")
    XCTAssertNil(negative.availableCapacity)
    XCTAssertNil(negative.totalCapacity)
    let normal = try await stats(available: "1000", used: "24")
    XCTAssertEqual(normal.totalCapacity, 1_024)
  }

  /// Names arrive percent-encoded in the href in whatever form the server
  /// keeps them: decomposed (e + ◌́) or composed, right-to-left, with bidi
  /// controls, astral. They stay as sent, each spelling its own item, and the
  /// URL built from a name leads back to the server's path.
  func testUnicodeNamesSurviveTheHrefRoundTrip() async throws {
    let names = [
      "Café NFC.txt", "Cafe\u{301} NFD.txt", "مجلد عربي", "תיקייה", "report\u{202E}txt.exe",
      "📸 Trip 2026", "日本語のフォルダ", "mixed עברית and English",
      // A percent sign is a character of the name, never a second encoding.
      "Budget 100%.xlsx", "Report%20Final.pdf", "Report Final.pdf", "a%2Fb.txt", "b.txt",
    ]
    var xml =
      "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/files/me/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
    for name in names {
      let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
      xml +=
        "<d:response><d:href>/dav/files/me/\(encoded)</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
    }
    xml += "</d:multistatus>"
    let listing = xml
    StubURLProtocol.install { request in
      request.method == "PROPFIND" && request.path == "/dav/files/me/"
        ? StubURLProtocol.Reply(207, xml: listing) : StubURLProtocol.Reply(404)
    }
    let items = try await provider.list(root, includeHidden: false)
    XCTAssertEqual(
      items.map(\.name), names, "kept as the server spells them, form and direction included")
    XCTAssertEqual(
      Set(items.map(\.id)).count, names.count,
      "these names differ beyond their Unicode form, so each is its own item")
    for (item, name) in zip(items, names) {
      let http = try WebDAVProvider.httpURL(for: item.url)
      XCTAssertEqual(http.lastPathComponent, name)
      XCTAssertEqual(http.path, "/dav/files/me/\(name)")
    }
  }
}

/// A challenge needs a sender; the delegate under test never calls it.
private final class ChallengeSender: NSObject, URLAuthenticationChallengeSender {
  func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
  func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
  func cancel(_ challenge: URLAuthenticationChallenge) {}
}
