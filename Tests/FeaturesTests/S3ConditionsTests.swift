import XCTest

/// S3 writes that must not clobber: uploads only onto free keys, moves and
/// deletes only of the versions listed, and no change to a folder whose
/// listing was cut short.
@MainActor
final class S3ConditionsTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var provider: S3Provider!
  var root: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    let server = RemoteServer(
      kind: .s3, name: "My Storage", address: "https://objects.example.com", user: "AK",
      region: "auto",
      bucket: "photos")
    try await servers.save(server, secret: "SK")
    root = try XCTUnwrap(server.rootURL)
    provider = S3Provider(
      clients: servers.s3Clients,
      cache: RemoteCache(root: harness.root.appendingPathComponent("cache")))
    StubURLProtocol.install { _ in StubURLProtocol.Reply(500) }
  }

  override func tearDown() { harness.tearDown() }

  nonisolated static let emptyFolder =
    "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>"

  /// Trip/ with two objects and their ETags, listed without a delimiter.
  nonisolated static let trip = """
    <ListBucketResult><IsTruncated>false</IsTruncated>
    <Contents><Key>Trip/a.jpg</Key><Size>1</Size><ETag>"ea"</ETag></Contents>
    <Contents><Key>Trip/b.jpg</Key><Size>1</Size><ETag>"eb"</ETag></Contents>
    </ListBucketResult>
    """

  private var writes: [StubURLProtocol.Recorded] {
    StubURLProtocol.requests.filter { $0.method != "GET" && $0.method != "HEAD" }
  }

  func testAKeyThatAppearedSinceTheListingIsNeverReplaced() async throws {
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, xml: S3ConditionsTests.emptyFolder)
        : StubURLProtocol.Reply(412)  // someone uploaded new.txt meanwhile
    }
    do {
      _ = try await provider.createFile(in: root, name: "new.txt", contents: Data("hi".utf8))
      XCTFail("the other upload would have been replaced")
    } catch RemoteError.exists(let name) {
      XCTAssertEqual(name, "new.txt")
    }
    XCTAssertEqual(writes.map { $0.headers["if-none-match"] }, ["*"])
  }

  // MARK: Files opened in another app and written back

  func testAVersionIsTheObjectsETagAndSize() async throws {
    StubURLProtocol.install { request in
      request.method == "HEAD"
        ? StubURLProtocol.Reply(200, headers: ["ETag": "\"e1\"", "Content-Length": "7"])
        : StubURLProtocol.Reply(500)
    }
    let version = try await provider.version(of: root.appendingPathComponent("notes.txt"))
    XCTAssertEqual(version, RemoteVersion(etag: "\"e1\"", size: 7, modified: nil))
  }

  func testAnObjectWrittenMeanwhileIsNotReplaced() async throws {
    let local = try harness.file("notes.txt", bytes: 7)
    StubURLProtocol.install { _ in StubURLProtocol.Reply(412) }
    do {
      try await provider.store(
        local, at: root.appendingPathComponent("notes.txt"),
        when: .unchanged(RemoteVersion(etag: "\"e1\"")))
      XCTFail("the other write would have been replaced")
    } catch RemoteError.changedMeanwhile(let name) {
      XCTAssertEqual(name, "notes.txt")
    }
    XCTAssertEqual(writes.map { $0.headers["if-match"] }, ["\"e1\""])
    XCTAssertEqual(writes.map { $0.headers["if-none-match"] }, [nil])
  }

  /// Nothing names the version to replace: the write carries no condition
  /// rather than one the storage can only refuse.
  func testAVersionWithoutAnETagIsWrittenWithoutACondition() async throws {
    let local = try harness.file("notes.txt", bytes: 7)
    StubURLProtocol.install { _ in StubURLProtocol.Reply(200) }
    try await provider.store(
      local, at: root.appendingPathComponent("notes.txt"), when: .unchanged(RemoteVersion()))
    XCTAssertEqual(writes.map { $0.headers["if-match"] }, [nil])
    XCTAssertEqual(writes.map { $0.headers["if-none-match"] }, [nil])
  }

  func testAnObjectThatIsGoneIsReportedAsGone() async throws {
    let local = try harness.file("notes.txt", bytes: 7)
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(
        404, xml: "<Error><Code>NoSuchKey</Code><Message>gone</Message></Error>")
    }
    do {
      try await provider.store(
        local, at: root.appendingPathComponent("notes.txt"),
        when: .unchanged(RemoteVersion(etag: "\"e1\"")))
      XCTFail("nothing is there to replace")
    } catch RemoteError.notFound {
    }
  }

  /// Storage that does not know the condition answers 501: the write goes
  /// again without it, and later writes do not ask again.
  func testStorageWithoutConditionalWritesStillTakesUploads() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET" { return StubURLProtocol.Reply(200, xml: Self.emptyFolder) }
      return request.headers["if-none-match"] == nil
        ? StubURLProtocol.Reply(200) : StubURLProtocol.Reply(501)
    }
    _ = try await provider.createFile(in: root, name: "one.txt", contents: Data())
    _ = try await provider.createFile(in: root, name: "two.txt", contents: Data())
    XCTAssertEqual(
      writes.map { "\($0.path) \($0.headers["if-none-match"] ?? "-")" },
      ["/photos/one.txt *", "/photos/one.txt -", "/photos/two.txt -"])
  }

  /// b.jpg is written again between its copy and its delete: the delete
  /// refuses (412), the new version stays, and the move says so.
  func testAMoveLeavesAnObjectWrittenInBetween() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET" {
        return StubURLProtocol.Reply(
          200, xml: request.query.contains("delimiter") ? Self.emptyFolder : Self.trip)
      }
      if request.method == "DELETE", request.path.hasSuffix("b.jpg") {
        return StubURLProtocol.Reply(412)
      }
      return StubURLProtocol.Reply(200)
    }
    do {
      _ = try await provider.rename(
        root.appendingPathComponent("Trip", isDirectory: true), to: "Journey")
      XCTFail("the changed object must be reported")
    } catch RemoteError.changedMeanwhile(let name) {
      XCTAssertEqual(name, "Trip")
    }
    XCTAssertEqual(
      writes.map {
        "\($0.method) \($0.path) \($0.headers["x-amz-copy-source-if-match"] ?? $0.headers["if-match"] ?? "")"
      },
      [
        "PUT /photos/Journey/a.jpg \"ea\"", "PUT /photos/Journey/b.jpg \"eb\"",
        "DELETE /photos/Trip/a.jpg \"ea\"", "DELETE /photos/Trip/b.jpg \"eb\"",
      ])
    XCTAssertTrue(
      writes.filter { $0.method == "PUT" }.allSatisfy { $0.headers["if-none-match"] == "*" })
  }

  /// A copy whose source changed since the listing fails before anything
  /// is deleted.
  func testASourceChangedBeforeItsCopyStopsTheMoveBeforeAnyDelete() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET" {
        return StubURLProtocol.Reply(
          200, xml: request.query.contains("delimiter") ? Self.emptyFolder : Self.trip)
      }
      if request.method == "HEAD", request.path.hasSuffix("Journey/b.jpg") {
        return StubURLProtocol.Reply(404)  // the new key is free, so the source is what changed
      }
      return request.path.hasSuffix("b.jpg")
        ? StubURLProtocol.Reply(412) : StubURLProtocol.Reply(200)
    }
    do {
      _ = try await provider.rename(
        root.appendingPathComponent("Trip", isDirectory: true), to: "Journey")
      XCTFail("the changed source must stop the move")
    } catch RemoteError.changedMeanwhile {
    }
    XCTAssertFalse(writes.contains { $0.method == "DELETE" }, "nothing of the original was deleted")
  }

  /// A copy can fail inside a 200 answer: the body is then an Error
  /// document, and the object is not at the new key.
  func testACopyThatFailedInsideA200StopsTheMoveBeforeAnyDelete() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET" {
        return StubURLProtocol.Reply(
          200, xml: request.query.contains("delimiter") ? Self.emptyFolder : Self.trip)
      }
      return request.path.hasSuffix("Journey/b.jpg")
        ? StubURLProtocol.Reply(
          200, xml: "<Error><Code>InternalError</Code><Message>try again</Message></Error>")
        : StubURLProtocol.Reply(200, xml: "<CopyObjectResult><ETag>\"e\"</ETag></CopyObjectResult>")
    }
    do {
      _ = try await provider.rename(
        root.appendingPathComponent("Trip", isDirectory: true), to: "Journey")
      XCTFail("an object that was not copied must stop the move")
    } catch RemoteError.server(let status, let message) {
      XCTAssertEqual(status, 200)
      XCTAssertEqual(message, "InternalError: try again")
    }
    XCTAssertFalse(writes.contains { $0.method == "DELETE" }, "nothing of the original was deleted")
  }

  /// The same 412 also answers a copy onto a key that appeared meanwhile:
  /// the target, looked at, tells that apart from a changed source.
  func testACopyOntoAKeyTakenMeanwhileSaysTheNameIsTaken() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET" {
        return StubURLProtocol.Reply(
          200, xml: request.query.contains("delimiter") ? Self.emptyFolder : Self.trip)
      }
      if request.method == "HEAD" {
        return StubURLProtocol.Reply(request.path.hasSuffix("Journey/b.jpg") ? 200 : 404)
      }
      return request.path.hasSuffix("Journey/b.jpg")
        ? StubURLProtocol.Reply(412) : StubURLProtocol.Reply(200)
    }
    do {
      _ = try await provider.rename(
        root.appendingPathComponent("Trip", isDirectory: true), to: "Journey")
      XCTFail("the taken key must stop the move")
    } catch RemoteError.exists(let name) {
      XCTAssertEqual(name, "b.jpg")
    }
    XCTAssertFalse(writes.contains { $0.method == "DELETE" })
  }

  /// A folder listed only up to the cap would be renamed or deleted in part
  /// and reported done: nothing is changed instead.
  func testAFolderLargerThanTheCapIsNotChangedAtAll() async throws {
    let contents = (0..<S3Client.keysPerPage).map {
      "<Contents><Key>Big/k\($0)</Key><Size>1</Size></Contents>"
    }
    .joined()
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return StubURLProtocol.Reply(200) }
      let token =
        URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "continuation-token" }?.value ?? "p0"
      let page = token
      let next = "p\((Int(page.dropFirst()) ?? 0) + 1)"
      return StubURLProtocol.Reply(
        200,
        xml:
          "<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>\(next)</NextContinuationToken>\(contents)</ListBucketResult>"
      )
    }
    do {
      try await provider.deletePermanently([root.appendingPathComponent("Big", isDirectory: true)])
      XCTFail("a cut-short listing must not be acted on")
    } catch RemoteError.tooManyObjects(let name) {
      XCTAssertEqual(name, "Big")
    }
    XCTAssertTrue(writes.isEmpty, "not one object was deleted")
  }

  /// A service that answers in the older form says "cut short" and names
  /// no next page: the keys read are a part of the folder, never all of it.
  func testAListingCutShortWithoutATokenIsNotTheFolder() async throws {
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return StubURLProtocol.Reply(204) }
      return StubURLProtocol.Reply(
        200,
        xml:
          "<ListBucketResult><IsTruncated>true</IsTruncated><Contents><Key>Big/a</Key><Size>1</Size><ETag>\"ea\"</ETag></Contents></ListBucketResult>"
      )
    }
    let folder = root.appendingPathComponent("Big", isDirectory: true)
    do {
      try await provider.deletePermanently([folder])
      XCTFail("a part of the folder must not be deleted as the folder")
    } catch RemoteError.malformedResponse {
    }
    do {
      _ = try await provider.rename(folder, to: "Renamed")
      XCTFail("a part of the folder must not be renamed as the folder")
    } catch RemoteError.malformedResponse {
    }
    XCTAssertTrue(writes.isEmpty, "\(writes.map { "\($0.method) \($0.path)" })")
    do {
      _ = try await provider.list(folder, includeHidden: false)
      XCTFail("a part of the folder must not be shown as the folder")
    } catch RemoteError.malformedResponse {
    }
  }

  func testAListingThatNeverAdvancesIsNotActedOnEither() async throws {
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return StubURLProtocol.Reply(200) }
      return StubURLProtocol.Reply(
        200,
        xml:
          "<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>same</NextContinuationToken><Contents><Key>Big/a</Key><Size>1</Size></Contents></ListBucketResult>"
      )
    }
    do {
      try await provider.deletePermanently([root.appendingPathComponent("Big", isDirectory: true)])
      XCTFail("a stuck listing must not be acted on")
    } catch RemoteError.malformedResponse {
    }
    XCTAssertTrue(writes.isEmpty)
  }
}
