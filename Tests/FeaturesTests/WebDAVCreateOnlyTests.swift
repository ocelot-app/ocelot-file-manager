import XCTest

/// WebDAV uploads create only: a file that appeared under the name since
/// the listing, in any case, is reported and never replaced.
@MainActor
final class WebDAVCreateOnlyTests: XCTestCase {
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
  }

  override func tearDown() { harness.tearDown() }

  private var puts: [StubURLProtocol.Recorded] {
    StubURLProtocol.requests.filter { $0.method == "PUT" }
  }

  func testAPutAsksTheServerNotToReplaceAndA412IsReported() async throws {
    StubURLProtocol.install { request in
      request.method == "PUT" ? StubURLProtocol.Reply(412) : WebDAVTests.listingHandler(request)
    }
    do {
      _ = try await provider.createFile(in: root, name: "new.txt", contents: Data("hi".utf8))
      XCTFail("the file that appeared meanwhile would have been replaced")
    } catch RemoteError.exists(let name) {
      XCTAssertEqual(name, "new.txt")
    }
    XCTAssertEqual(puts.map { $0.headers["if-none-match"] }, ["*"])
  }

  /// "Café notes.txt" is listed; a name differing only in case gets a
  /// keep-both number: many servers would take it for the same file.
  func testANameTakenInAnotherCaseIsNumbered() async throws {
    StubURLProtocol.install { request in
      request.method == "PUT" ? StubURLProtocol.Reply(201) : WebDAVTests.listingHandler(request)
    }
    let created = try await provider.createFile(
      in: root, name: "CAFÉ NOTES.txt", contents: Data())
    XCTAssertEqual(created.lastPathComponent, "CAFÉ NOTES 2.txt")
    let folder = try harness.dir("Café Notes.txt")  // a folder upload follows the same rule
    let landed = try await provider.upload(folder, into: root) { _, _ in }
    XCTAssertEqual(landed.lastPathComponent, "Café Notes.txt 2", "a folder has no extension")
  }
}
