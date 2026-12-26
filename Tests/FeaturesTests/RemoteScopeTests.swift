import XCTest

/// A change on a server touches only what the user chose: never the
/// folder a server opens at, never a bucket, and never an object outside
/// the folder, whatever the server lists.
@MainActor
final class RemoteScopeTests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var storage: S3Provider!
  var storageRoot: URL!
  var cloud: WebDAVProvider!
  var cloudRoot: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    let cache = RemoteCache(root: harness.root.appendingPathComponent("cache"))
    let bucket = RemoteServer(
      kind: .s3, name: "My Storage", address: "https://objects.example.com", user: "AK",
      region: "auto", bucket: "photos")
    try await servers.save(bucket, secret: "SK")
    storageRoot = try XCTUnwrap(bucket.rootURL)
    storage = S3Provider(clients: servers.s3Clients, cache: cache)
    let share = RemoteServer(
      kind: .webdav, name: "Cloud", address: "https://cloud.example.com/dav/files/me/", user: "me")
    try await servers.save(share, secret: "secret")
    cloudRoot = try XCTUnwrap(share.rootURL)
    cloud = WebDAVProvider(clients: servers.webdavClients, cache: cache)
    StubURLProtocol.install { _ in StubURLProtocol.Reply(200) }
  }

  override func tearDown() { harness.tearDown() }

  private var writes: [String] {
    StubURLProtocol.requests.filter { !["GET", "HEAD", "PROPFIND"].contains($0.method) }
      .map { "\($0.method) \($0.path)" }
  }

  private func listing(_ keys: [String]) -> String {
    let contents = keys.map { "<Contents><Key>\($0)</Key><Size>1</Size></Contents>" }.joined()
    return "<ListBucketResult><IsTruncated>false</IsTruncated>\(contents)</ListBucketResult>"
  }

  // MARK: S3

  func testAServiceThatIgnoresThePrefixLosesNothingOutsideTheFolder() async throws {
    let everything = listing(["photos/a.jpg", "photos-old/b.jpg", "photos.txt", "other/c.jpg"])
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, xml: everything) : StubURLProtocol.Reply(200)
    }
    let folder = storageRoot.appendingPathComponent("photos", isDirectory: true)
    do {
      try await storage.deletePermanently([folder])
      XCTFail("keys outside the folder must stop the deletion")
    } catch RemoteError.malformedResponse {
    }
    do {
      _ = try await storage.move(
        [folder], into: storageRoot.appendingPathComponent("archive", isDirectory: true))
      XCTFail("keys outside the folder must stop the move")
    } catch RemoteError.malformedResponse {
    }
    XCTAssertEqual(writes, [], "not one object was copied or deleted")
  }

  func testAFolderIsDeletedByItsOwnPrefixOnly() async throws {
    let inside = listing(["photos/", "photos/a.jpg", "photos/deep/b.jpg"])
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, xml: inside) : StubURLProtocol.Reply(204)
    }
    try await storage.deletePermanently([
      storageRoot.appendingPathComponent("photos", isDirectory: true)
    ])
    let asked = try XCTUnwrap(StubURLProtocol.requests.first { $0.method == "GET" })
    XCTAssertTrue(asked.query.contains("prefix=photos%2F"), "the slash keeps photos-old out")
    XCTAssertEqual(
      writes.sorted(),
      ["DELETE /photos/photos/", "DELETE /photos/photos/a.jpg", "DELETE /photos/photos/deep/b.jpg"])
  }

  func testTheBucketItselfIsNeverDeletedRenamedOrMoved() async throws {
    let nothing = listing([])
    StubURLProtocol.install { request in
      request.method == "GET"
        ? StubURLProtocol.Reply(200, xml: nothing) : StubURLProtocol.Reply(200)
    }
    do {
      try await storage.deletePermanently([storageRoot])
      XCTFail("a request on the bucket deletes the bucket")
    } catch FileSystemError.unsupported {
    }
    do {
      _ = try await storage.move(
        [storageRoot], into: storageRoot.appendingPathComponent("x", isDirectory: true))
      XCTFail("the bucket is not an item to move")
    } catch FileSystemError.unsupported {
    }
    XCTAssertEqual(writes, [])
    XCTAssertFalse(StubURLProtocol.requests.contains { $0.method == "HEAD" }, "not even asked")
  }

  func testAMarkRightAfterTheSlashStaysPartOfTheName() async throws {
    // "/" and a combining accent read as one character that is no slash.
    let marked = "Trip/\u{301}x.jpg"
    XCTAssertEqual(S3Provider.lastComponent(of: marked), "\u{301}x.jpg")
    XCTAssertEqual(S3Provider.suffix(of: marked, under: "Trip/"), "\u{301}x.jpg")
    XCTAssertNil(S3Provider.suffix(of: "Trip-old/x.jpg", under: "Trip/"))
    XCTAssertNil(S3Provider.suffix(of: "Tri", under: "Trip/"))
    XCTAssertEqual(S3Provider.lastComponent(of: "a/b/"), "b")
    XCTAssertEqual(S3Provider.lastComponent(of: "plain"), "plain")

    let inside = listing(["Trip/", marked])
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return StubURLProtocol.Reply(200) }
      return StubURLProtocol.Reply(
        200,
        xml: request.query.contains("delimiter")
          ? "<ListBucketResult><IsTruncated>false</IsTruncated><CommonPrefixes><Prefix>Trip/</Prefix></CommonPrefixes></ListBucketResult>"
          : inside)
    }
    _ = try await storage.rename(
      storageRoot.appendingPathComponent("Trip", isDirectory: true), to: "Journey")
    let copies = StubURLProtocol.requests.filter { $0.method == "PUT" }.map(\.path)
    XCTAssertEqual(
      copies.map { $0.precomposedStringWithCanonicalMapping.unicodeScalars.count }.sorted(),
      ["/photos/Journey/", "/photos/Journey/\u{301}x.jpg"].map {
        $0.precomposedStringWithCanonicalMapping.unicodeScalars.count
      }.sorted(), "the mark is not cut off the new key")
    XCTAssertTrue(copies.contains { $0.unicodeScalars.contains("\u{301}") })
  }

  // MARK: WebDAV

  func testTheFolderAServerOpensAtIsNeverDeletedRenamedOrMoved() async throws {
    do {
      try await cloud.deletePermanently([cloudRoot])
      XCTFail("one DELETE there removes everything the server shares")
    } catch FileSystemError.unsupported {
    }
    do {
      _ = try await cloud.rename(cloudRoot, to: "elsewhere")
      XCTFail("the top folder has no name to change")
    } catch FileSystemError.unsupported {
    }
    do {
      _ = try await cloud.move(
        [cloudRoot], into: cloudRoot.appendingPathComponent("Photos", isDirectory: true))
      XCTFail("the top folder does not move")
    } catch FileSystemError.unsupported {
    }
    XCTAssertEqual(StubURLProtocol.requests.map(\.method), [], "nothing was sent at all")
  }

  func testOneRootInTheSelectionKeepsTheOtherItemsToo() async throws {
    let file = cloudRoot.appendingPathComponent("notes.txt")
    do {
      try await cloud.deletePermanently([file, cloudRoot])
      XCTFail("the selection holds the top folder")
    } catch FileSystemError.unsupported {
    }
    XCTAssertEqual(writes, [])
  }

  func testNamesThatLeaveTheFolderAreRefusedBeforeAnyRequest() async throws {
    let file = cloudRoot.appendingPathComponent("notes.txt")
    for name in ["../escape", "a/b", "..", ".", "", "x\0y"] {
      do {
        _ = try await cloud.rename(file, to: name)
        XCTFail("\(name.debugDescription) is not one name")
      } catch FileOperationError.invalidName {
      }
      do {
        _ = try await storage.rename(storageRoot.appendingPathComponent("a.jpg"), to: name)
        XCTFail("\(name.debugDescription) is not one name")
      } catch FileOperationError.invalidName {
      }
    }
    XCTAssertEqual(StubURLProtocol.requests.map(\.method), [])
  }
}
