import XCTest

/// S3: Signature V4 against the service's published examples, listings
/// and mutations through a URLProtocol stub, the folder emulation.
@MainActor
final class S3Tests: XCTestCase {
  var harness: PaneHarness!
  var servers: RemoteServers!
  var provider: S3Provider!
  var root: URL!

  static let exampleDate = Date(timeIntervalSince1970: 1_369_353_600)  // 20130524T000000Z
  static let exampleCredentials = SigV4.Credentials(
    accessKey: "AKIAIOSFODNN7EXAMPLE",
    secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")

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

  // MARK: Signature V4 (the service's "Signature Calculations for the Authorization Header" examples)

  func testGetObjectExampleSignature() {
    let request = SigV4.Request(
      method: "GET", path: "/test.txt", query: [],
      headers: [
        "host": "examplebucket.s3.amazonaws.com", "range": "bytes=0-9",
        "x-amz-content-sha256": SigV4.emptyPayloadHash, "x-amz-date": "20130524T000000Z",
      ],
      payloadHash: SigV4.emptyPayloadHash, date: Self.exampleDate)
    let authorization = SigV4.sign(request, with: Self.exampleCredentials)
    XCTAssertEqual(
      authorization,
      "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, "
        + "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
        + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
  }

  func testPutObjectExampleSignature() {
    let payload = Data("Welcome to Amazon S3.".utf8)
    let hash = SigV4.hex(SigV4.sha256(payload))
    XCTAssertEqual(hash, "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072")
    let request = SigV4.Request(
      method: "PUT", path: SigV4.encodedPath("/test$file.text"), query: [],
      headers: [
        "host": "examplebucket.s3.amazonaws.com", "date": "Fri, 24 May 2013 00:00:00 GMT",
        "x-amz-content-sha256": hash, "x-amz-date": "20130524T000000Z",
        "x-amz-storage-class": "REDUCED_REDUNDANCY",
      ],
      payloadHash: hash, date: Self.exampleDate)
    let authorization = SigV4.sign(request, with: Self.exampleCredentials)
    XCTAssertTrue(
      authorization.hasSuffix(
        "Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd"), authorization
    )
  }

  func testGetBucketListExampleSignature() {
    let request = SigV4.Request(
      method: "GET", path: "/", query: [("max-keys", "2"), ("prefix", "J")],
      headers: [
        "host": "examplebucket.s3.amazonaws.com", "x-amz-content-sha256": SigV4.emptyPayloadHash,
        "x-amz-date": "20130524T000000Z",
      ],
      payloadHash: SigV4.emptyPayloadHash, date: Self.exampleDate)
    let authorization = SigV4.sign(request, with: Self.exampleCredentials)
    XCTAssertTrue(
      authorization.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature="),
      authorization)
    XCTAssertTrue(
      authorization.hasSuffix(
        "Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"), authorization
    )
    var reordered = request
    reordered.query = [("prefix", "J"), ("max-keys", "2")]
    XCTAssertEqual(
      SigV4.sign(reordered, with: Self.exampleCredentials), authorization,
      "query order does not change the signature")
  }

  func testEncodingAndTargets() throws {
    XCTAssertEqual(SigV4.encode("a b/é$"), "a%20b%2F%C3%A9%24")
    XCTAssertEqual(SigV4.encodedPath("photos/2026/a b.jpg"), "/photos/2026/a%20b.jpg")
    XCTAssertEqual(
      SigV4.canonicalQuery([("prefix", "a/b"), ("list-type", "2")]), "list-type=2&prefix=a%2Fb")
    let amazon = S3Client(
      endpoint: try XCTUnwrap(S3Client.standardEndpoint(region: "eu-west-1")),
      credentials: Self.exampleCredentials, virtualHosted: true)
    let virtual = try XCTUnwrap(amazon.target(bucket: "photos", key: "a/b.jpg"))
    XCTAssertEqual(virtual.url.absoluteString, "https://photos.s3.eu-west-1.amazonaws.com/a/b.jpg")
    XCTAssertEqual(virtual.path, "/a/b.jpg")
    XCTAssertEqual(virtual.host, "photos.s3.eu-west-1.amazonaws.com")
    let selfHosted = S3Client(
      endpoint: try XCTUnwrap(URL(string: "http://storage.local:9000")),
      credentials: Self.exampleCredentials, virtualHosted: false)
    let pathStyle = try XCTUnwrap(selfHosted.target(bucket: "photos", key: "a/b.jpg"))
    XCTAssertEqual(pathStyle.url.absoluteString, "http://storage.local:9000/photos/a/b.jpg")
    XCTAssertEqual(pathStyle.host, "storage.local:9000")
  }

  // MARK: Requests

  nonisolated static let page1 = """
    <?xml version="1.0" encoding="UTF-8"?>
    <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
      <Name>photos</Name><Prefix>2026/</Prefix><Delimiter>/</Delimiter><IsTruncated>true</IsTruncated>
      <NextContinuationToken>tok1</NextContinuationToken>
      <Contents><Key>2026/</Key><Size>0</Size><LastModified>2026-10-01T10:00:00.000Z</LastModified></Contents>
      <Contents><Key>2026/a b.jpg</Key><Size>1234</Size><LastModified>2026-10-02T10:00:00.000Z</LastModified></Contents>
      <CommonPrefixes><Prefix>2026/Trip/</Prefix></CommonPrefixes>
    </ListBucketResult>
    """
  nonisolated static let page2 = """
    <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
      <IsTruncated>false</IsTruncated>
      <Contents><Key>2026/.secret</Key><Size>1</Size></Contents>
      <Contents><Key>2026/z.png</Key><Size>9</Size><LastModified>2026-10-03T10:00:00Z</LastModified></Contents>
    </ListBucketResult>
    """

  private func stubBucket() {
    StubURLProtocol.install { request in
      if request.method == "GET", request.query.contains("list-type=2") {
        return StubURLProtocol.Reply(
          200,
          xml: request.query.contains("continuation-token=tok1") ? S3Tests.page2 : S3Tests.page1)
      }
      if request.method == "GET" {
        return StubURLProtocol.Reply(200, body: Data("object body".utf8))
      }
      if request.method == "POST", request.query == "uploads=" {
        return StubURLProtocol.Reply(
          200,
          xml:
            "<InitiateMultipartUploadResult><UploadId>upload-1</UploadId></InitiateMultipartUploadResult>"
        )
      }
      return StubURLProtocol.Reply(200, headers: ["ETag": "\"etag-\(request.query)\""])
    }
  }

  func testAPrefixListsLikeAFolderAcrossPages() async throws {
    stubBucket()
    let folder = root.appendingPathComponent("2026", isDirectory: true)
    let items = try await provider.list(folder, includeHidden: false)
    XCTAssertEqual(
      items.map(\.name), ["Trip", "a b.jpg", "z.png"],
      "the folder marker and hidden keys are left out")
    XCTAssertTrue(items[0].isNavigable)
    XCTAssertEqual(items[0].url.absoluteString, "s3://my-storage/2026/Trip/")
    XCTAssertEqual(items[1].size, 1234)
    XCTAssertNotNil(items[1].modified)
    XCTAssertEqual(items[1].url.absoluteString, "s3://my-storage/2026/a%20b.jpg")
    let requests = StubURLProtocol.requests
    XCTAssertEqual(requests.count, 2, "two pages")
    XCTAssertEqual(requests[0].url.host, "objects.example.com")
    XCTAssertEqual(requests[0].path, "/photos", "path-style on a custom endpoint")
    XCTAssertTrue(requests[0].query.contains("prefix=2026%2F"))
    XCTAssertTrue(requests[0].query.contains("delimiter=%2F"))
    XCTAssertTrue(
      requests[0].headers["authorization"]?.hasPrefix("AWS4-HMAC-SHA256 Credential=AK/") ?? false)
    XCTAssertEqual(requests[0].headers["x-amz-content-sha256"], SigV4.emptyPayloadHash)
    let location = try provider.location(of: items[1].url)
    XCTAssertEqual(location.bucket, "photos")
    XCTAssertEqual(location.key, "2026/a b.jpg")
    XCTAssertEqual(try provider.location(of: folder).key, "2026/")
    XCTAssertEqual(try provider.location(of: root).key, "")
  }

  func testWithoutABucketTheRootListsBucketsAndIsReadOnly() async throws {
    let server = RemoteServer(kind: .s3, name: "All", address: "", user: "AK", region: "us-east-1")
    try await servers.save(server, secret: "SK")
    StubURLProtocol.install { request in
      guard request.url.host == "s3.us-east-1.amazonaws.com" else {
        return StubURLProtocol.Reply(200, xml: S3Tests.page2)
      }
      return StubURLProtocol.Reply(
        200,
        xml: """
          <ListAllMyBucketsResult><Buckets><Bucket><Name>alpha</Name></Bucket><Bucket><Name>beta</Name></Bucket></Buckets></ListAllMyBucketsResult>
          """)
    }
    let all = try XCTUnwrap(server.rootURL)
    let buckets = try await provider.list(all, includeHidden: false)
    XCTAssertEqual(buckets.map(\.name), ["alpha", "beta"])
    XCTAssertEqual(
      StubURLProtocol.requests.first?.url.host, "s3.us-east-1.amazonaws.com",
      "the standard endpoint when none is given")
    let stats = try await provider.directoryStats(all)
    XCTAssertFalse(stats.isWritable, "buckets are made in the console")
    XCTAssertFalse(provider.changesItems(in: all), "and removed there")
    XCTAssertTrue(
      provider.changesItems(in: all.appendingPathComponent("alpha", isDirectory: true)))
    let inside = try await provider.list(
      all.appendingPathComponent("alpha", isDirectory: true), includeHidden: false)
    XCTAssertEqual(inside.map(\.name), ["z.png"])
    XCTAssertEqual(
      StubURLProtocol.requests.last?.url.host, "alpha.s3.us-east-1.amazonaws.com",
      "virtual-hosted on the standard endpoint")
    let location = try provider.location(of: all.appendingPathComponent("alpha/x/y.txt"))
    XCTAssertEqual(location.bucket, "alpha")
    XCTAssertEqual(location.key, "x/y.txt")
  }

  func testFoldersAreMarkersAndRenameCopiesThenDeletesEveryKey() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET", request.query.contains("list-type=2") {
        if request.query.contains("delimiter") {
          return StubURLProtocol.Reply(
            200,
            xml: """
              <ListBucketResult><IsTruncated>false</IsTruncated><CommonPrefixes><Prefix>2026/Trip/</Prefix></CommonPrefixes>
              <Contents><Key>2026/a.jpg</Key><Size>1</Size></Contents></ListBucketResult>
              """)
        }
        return StubURLProtocol.Reply(
          200,
          xml: """
            <ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>2026/Trip/</Key><Size>0</Size></Contents>
            <Contents><Key>2026/Trip/x.jpg</Key><Size>1</Size></Contents><Contents><Key>2026/Trip/deep/y.jpg</Key><Size>1</Size></Contents></ListBucketResult>
            """)
      }
      return StubURLProtocol.Reply(200)
    }
    let folder = root.appendingPathComponent("2026", isDirectory: true)
    let created = try await provider.createFolder(in: folder, name: "Trip")
    XCTAssertEqual(created.lastPathComponent, "Trip 2", "numbered past the existing prefix")
    let marker = try XCTUnwrap(StubURLProtocol.requests.last)
    XCTAssertEqual(marker.method, "PUT")
    XCTAssertEqual(marker.path, "/photos/2026/Trip 2/")
    XCTAssertEqual(marker.body?.count ?? 0, 0)

    StubURLProtocol.install { request in
      if request.method == "GET" {
        return StubURLProtocol.Reply(
          200,
          xml: request.query.contains("delimiter")
            ? "<ListBucketResult><IsTruncated>false</IsTruncated><CommonPrefixes><Prefix>2026/Trip/</Prefix></CommonPrefixes></ListBucketResult>"
            : "<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>2026/Trip/</Key><Size>0</Size></Contents><Contents><Key>2026/Trip/x.jpg</Key><Size>1</Size></Contents><Contents><Key>2026/Trip/deep/y.jpg</Key><Size>1</Size></Contents></ListBucketResult>"
        )
      }
      return StubURLProtocol.Reply(200)
    }
    let renamed = try await provider.rename(
      folder.appendingPathComponent("Trip", isDirectory: true), to: "Journey")
    XCTAssertEqual(renamed.absoluteString, "s3://my-storage/2026/Journey/")
    let writes = StubURLProtocol.requests.filter { $0.method != "GET" }.map {
      "\($0.method) \($0.path) \($0.headers["x-amz-copy-source"] ?? "")"
    }
    XCTAssertEqual(
      writes,
      [
        "PUT /photos/2026/Journey/ /photos/2026/Trip/",
        "PUT /photos/2026/Journey/x.jpg /photos/2026/Trip/x.jpg",
        "PUT /photos/2026/Journey/deep/y.jpg /photos/2026/Trip/deep/y.jpg",
        "DELETE /photos/2026/Trip/ ", "DELETE /photos/2026/Trip/x.jpg ",
        "DELETE /photos/2026/Trip/deep/y.jpg ",
      ],
      "every key copied under the new prefix before any is deleted")

    try await provider.deletePermanently([folder.appendingPathComponent("Trip", isDirectory: true)])
    let deletes = StubURLProtocol.requests.filter { $0.method == "DELETE" }.map(\.path)
    XCTAssertEqual(
      deletes.suffix(3),
      ["/photos/2026/Trip/", "/photos/2026/Trip/x.jpg", "/photos/2026/Trip/deep/y.jpg"])
  }

  /// Without a length in the answer the object is asked for its size.
  func testAnObjectCutShortIsRefused() async throws {
    StubURLProtocol.install { request in
      guard request.method == "GET" else {
        return StubURLProtocol.Reply(200, headers: ["Content-Length": "20", "ETag": "\"1\""])
      }
      var reply = StubURLProtocol.Reply(200, body: Data("object body".utf8))
      reply.namesLength = false
      return reply
    }
    do {
      _ = try await provider.localCopy(root.appendingPathComponent("a.jpg"))
      XCTFail("a short download counts as whole")
    } catch RemoteError.malformedResponse(let detail) {
      XCTAssertTrue(detail.contains("11 of 20 bytes"), detail)
    }
  }

  func testUploadDownloadAndMultipart() async throws {
    stubBucket()
    let small = try harness.file("small.bin", bytes: 10)
    let landed = try await provider.upload(small, into: root) { _, _ in }
    XCTAssertEqual(landed.absoluteString, "s3://my-storage/small.bin")
    let put = try XCTUnwrap(StubURLProtocol.requests.last)
    XCTAssertEqual(put.method, "PUT")
    XCTAssertEqual(put.path, "/photos/small.bin")
    XCTAssertEqual(put.body?.count, 10)
    XCTAssertNotEqual(
      put.headers["x-amz-content-sha256"], SigV4.emptyPayloadHash, "the body is signed")

    let local = try await provider.localCopy(root.appendingPathComponent("2026/a b.jpg")).url
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "object body")
    XCTAssertEqual(StubURLProtocol.requests.last?.path, "/photos/2026/a b.jpg")

    let big = harness.root.appendingPathComponent("big.bin")
    let handle = FileManager.default.createFile(atPath: big.path, contents: nil)
    XCTAssertTrue(handle)
    let file = try FileHandle(forWritingTo: big)
    try file.truncate(atOffset: UInt64(S3Client.multipartThreshold + 1))
    try file.close()
    _ = try await provider.upload(big, into: root) { _, _ in }
    let parts = StubURLProtocol.requests.filter { $0.path == "/photos/big.bin" }.map {
      "\($0.method) \($0.query)"
    }
    XCTAssertEqual(parts.first, "POST uploads=")
    XCTAssertTrue(parts.contains { $0.hasPrefix("PUT partNumber=1&uploadId=") })
    XCTAssertEqual(parts.last, "POST uploadId=upload-1")
    XCTAssertEqual(
      parts.count,
      2 + Int((S3Client.multipartThreshold + 1 + S3Client.partSize - 1) / S3Client.partSize),
      "\(parts)")
  }

  func testErrorsCarryTheServersReason() async throws {
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(
        403,
        xml:
          "<Error><Code>InvalidAccessKeyId</Code><Message>The access key id you provided does not exist.</Message></Error>"
      )
    }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail()
    } catch RemoteError.authenticationFailed {
    }
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(
        404, xml: "<Error><Code>NoSuchKey</Code><Message>missing</Message></Error>")
    }
    do {
      try await provider.deletePermanently([root.appendingPathComponent("gone.txt")])
      XCTFail()
    } catch RemoteError.notFound(let name) {
      XCTAssertEqual(name, "gone.txt")
    }
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(
        500, xml: "<Error><Code>InternalError</Code><Message>try again</Message></Error>")
    }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail()
    } catch RemoteError.server(let status, let message) {
      XCTAssertEqual(status, 500)
      XCTAssertEqual(message, "InternalError: try again")
    }
    XCTAssertNil(S3XML.error(in: Data("<html>".utf8)))
  }

  /// Only a wrong key is "the user name or password": a key without a right,
  /// a clock that is off and a missing bucket each have their own text.
  func testEachRefusalNamesItsOwnCause() async throws {
    let cases: [(Int, String, RemoteError)] = [
      (403, "AccessDenied", .forbidden),
      (403, "RequestTimeTooSkewed", .clocksDiffer),
      (403, "SignatureDoesNotMatch", .authenticationFailed(root.host ?? "")),
    ]
    for (status, code, expected) in cases {
      StubURLProtocol.install { _ in
        StubURLProtocol.Reply(
          status, xml: "<Error><Code>\(code)</Code><Message>x</Message></Error>")
      }
      do {
        _ = try await provider.list(root, includeHidden: false)
        XCTFail(code)
      } catch let error as RemoteError {
        if case .authenticationFailed = expected {
          guard case .authenticationFailed = error else { return XCTFail("\(code): \(error)") }
        } else {
          XCTAssertEqual(error, expected, code)
        }
      }
    }
  }

  /// The signature covers the host, so no redirect can succeed: none is
  /// followed, and no request, upload body or download goes to the other host.
  func testARedirectIsNeverFollowedAndNothingGoesToTheOtherHost() async throws {
    StubURLProtocol.install { request in
      guard request.url.host == "objects.example.com" else {
        return StubURLProtocol.Reply(200, body: Data("other host".utf8))
      }
      return StubURLProtocol.Reply(307, headers: ["Location": "https://evil.example.com/x"])
    }
    do {
      _ = try await provider.list(root, includeHidden: false)
      XCTFail("a redirect fails the listing")
    } catch RemoteError.server(let status, let message) {
      XCTAssertEqual(status, 307)
      XCTAssertTrue(message.contains("evil.example.com"), message)
    }
    let small = try harness.file("small.bin", bytes: 10)
    do {
      _ = try await provider.upload(small, into: root) { _, _ in }
      XCTFail("a redirect fails the upload")
    } catch {}
    do {
      _ = try await provider.localCopy(root.appendingPathComponent("a.jpg"))
      XCTFail("a redirect fails the download")
    } catch {}
    XCTAssertFalse(StubURLProtocol.requests.isEmpty)
    XCTAssertFalse(
      StubURLProtocol.requests.contains { $0.url.host == "evil.example.com" },
      "\(StubURLProtocol.requests.map(\.url))")
  }

  // MARK: Hardening (G3)

  /// Cancelling is how uploads stop; the abort must still reach the server,
  /// or the parts stay there and cost money.
  func testACancelledMultipartUploadIsAborted() async throws {
    // Parts answer slowly, so the cancellation surely lands mid-upload.
    StubURLProtocol.install { request in
      if request.method == "GET", request.query.contains("list-type=2") {
        return StubURLProtocol.Reply(200, xml: S3Tests.page2)  // the free-name check
      }
      if request.method == "POST", request.query == "uploads=" {
        return StubURLProtocol.Reply(
          200,
          xml:
            "<InitiateMultipartUploadResult><UploadId>upload-1</UploadId></InitiateMultipartUploadResult>"
        )
      }
      if request.method == "PUT" { Thread.sleep(forTimeInterval: Self.slowPart) }
      return StubURLProtocol.Reply(200, headers: ["ETag": "\"etag-\(request.query)\""])
    }
    let big = harness.root.appendingPathComponent("big.bin")
    XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
    let file = try FileHandle(forWritingTo: big)
    try file.truncate(atOffset: UInt64(S3Client.multipartThreshold + S3Client.partSize * 2))
    try file.close()
    let provider = self.provider!
    let root = self.root!
    let upload = Task { try await provider.upload(big, into: root) { _, _ in } }
    let started = await waitUntil {
      StubURLProtocol.requests.contains { $0.method == "PUT" && $0.query.hasPrefix("partNumber=") }
    }
    XCTAssertTrue(started)
    upload.cancel()
    do {
      _ = try await upload.value
      XCTFail("cancelled")
    } catch is CancellationError {
    } catch let error as URLError where error.code == .cancelled {
      // cancelled inside a request rather than between parts: the same outcome
    }
    let aborted = await waitUntil {
      StubURLProtocol.requests.contains { $0.method == "DELETE" && $0.query == "uploadId=upload-1" }
    }
    XCTAssertTrue(aborted, "AbortMultipartUpload was sent despite the cancellation")
  }

  /// The end of a multipart upload can fail inside a 200 answer too: the
  /// object was not put together, so the upload fails and its parts go.
  func testAMultipartUploadWhoseEndFailedInsideA200IsNotAnUpload() async throws {
    StubURLProtocol.install { request in
      if request.method == "GET", request.query.contains("list-type=2") {
        return StubURLProtocol.Reply(200, xml: S3Tests.page2)  // the free-name check
      }
      if request.method == "POST", request.query == "uploads=" {
        return StubURLProtocol.Reply(
          200,
          xml:
            "<InitiateMultipartUploadResult><UploadId>upload-1</UploadId></InitiateMultipartUploadResult>"
        )
      }
      if request.method == "POST" {
        return StubURLProtocol.Reply(
          200, xml: "<Error><Code>InternalError</Code><Message>try again</Message></Error>")
      }
      return StubURLProtocol.Reply(200, headers: ["ETag": "\"etag-\(request.query)\""])
    }
    let big = harness.root.appendingPathComponent("big.bin")
    XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
    let file = try FileHandle(forWritingTo: big)
    try file.truncate(atOffset: UInt64(S3Client.multipartThreshold + 1))
    try file.close()
    do {
      _ = try await provider.upload(big, into: root) { _, _ in }
      XCTFail("the object was never put together")
    } catch RemoteError.server(let status, let message) {
      XCTAssertEqual(status, 200)
      XCTAssertEqual(message, "InternalError: try again")
    }
    XCTAssertTrue(
      StubURLProtocol.requests.contains {
        $0.method == "DELETE" && $0.query == "uploadId=upload-1"
      },
      "the parts were given up")
  }

  /// Long enough that six parts cannot finish before the test cancels.
  nonisolated static let slowPart: TimeInterval = 0.3

  // MARK: Keys that must not become paths (G2)

  func testDotKeysAreNeverListedAndChildrenStayInTheFolder() async throws {
    XCTAssertFalse(S3Provider.isListable(".", includeHidden: true))
    XCTAssertFalse(S3Provider.isListable("..", includeHidden: true))
    XCTAssertTrue(S3Provider.isListable(".secret", includeHidden: true))
    let hostile = """
      <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>false</IsTruncated>
        <Contents><Key>2026/..</Key><Size>1</Size></Contents>
        <Contents><Key>2026/.</Key><Size>1</Size></Contents>
        <Contents><Key>2026/ok.txt</Key><Size>2</Size></Contents>
        <CommonPrefixes><Prefix>2026/../</Prefix></CommonPrefixes>
      </ListBucketResult>
      """
    StubURLProtocol.install { request in
      request.query.contains("list-type=2")
        ? StubURLProtocol.Reply(200, xml: hostile)
        : StubURLProtocol.Reply(200, body: Data("object body".utf8))
    }
    let folder = root.appendingPathComponent("2026", isDirectory: true)
    let listed = try await provider.list(folder, includeHidden: true)
    XCTAssertEqual(listed.map(\.name), ["ok.txt"])
    let local = try await provider.localCopy(folder).url
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), ["ok.txt"])
    XCTAssertTrue(local.path.hasPrefix(harness.root.appendingPathComponent("cache").path))
    for item in [local, local.appendingPathComponent("ok.txt")] {
      XCTAssertNotNil(
        try QuarantineMark.properties(of: item),
        "\(item.lastPathComponent): Gatekeeper checks what comes from a server")
    }
  }

  /// S3 keys are bytes: `Report.pdf` and `report.pdf` are two objects, one
  /// file on a Mac. The second comes down as `report 2.pdf`, and the pane
  /// window has a sentence for it.
  func testKeysThatAreOneNameOnAMacComeDownUnderFreeNames() async throws {
    let listing = """
      <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>false</IsTruncated>
        <Contents><Key>2026/Report.pdf</Key><Size>16</Size></Contents>
        <Contents><Key>2026/report.pdf</Key><Size>16</Size></Contents>
      </ListBucketResult>
      """
    StubURLProtocol.install { request in
      request.query.contains("list-type=2")
        ? StubURLProtocol.Reply(200, xml: listing)
        : StubURLProtocol.Reply(200, body: Data(request.path.utf8))
    }
    let copy = try await provider.localCopy(root.appendingPathComponent("2026", isDirectory: true))
    XCTAssertEqual(
      copy.renamed,
      [RenamedItem(original: "report.pdf", local: "report 2.pdf", keptBy: "Report.pdf")])
    for (name, key) in [("Report.pdf", "Report.pdf"), ("report 2.pdf", "report.pdf")] {
      let body = try String(contentsOf: copy.url.appendingPathComponent(name), encoding: .utf8)
      XCTAssertEqual(body, "/photos/2026/\(key)", "\(name) holds its own object")
    }
    let message = try XCTUnwrap(WindowNotice.renamedDownloadsText(copy.renamed))
    XCTAssertTrue(message.contains("report 2.pdf") && message.contains("Report.pdf"), message)
    XCTAssertNil(WindowNotice.renamedDownloadsText([]), "nothing renamed, nothing said")
  }

  /// A key is decoded once from the URL: `My%20File.pdf` is an object of its
  /// own, and composed, decomposed, right-to-left or astral keys come back
  /// exactly as the bucket spells them.
  func testKeysAreDecodedOnceAndUnicodeKeysRoundTrip() async throws {
    let percent = try provider.location(of: root.appendingPathComponent("My%20File.pdf"))
    XCTAssertEqual(percent.key, "My%20File.pdf")
    let keys = [
      "Cafe\u{301}/NFD.txt", "Café/NFC.txt", "مجلد/ملف.txt", "📸/trip.jpg", "report\u{202E}txt.exe",
      "日本語/ファイル", "עברית and English",
    ]
    for key in keys {
      XCTAssertEqual(try provider.location(of: root.appendingPathComponent(key)).key, key, key)
    }
    var xml =
      "<ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><IsTruncated>false</IsTruncated>"
    for key in keys where !key.contains("/") {
      xml += "<Contents><Key>\(key)</Key><Size>1</Size></Contents>"
    }
    xml += "</ListBucketResult>"
    let listing = xml
    StubURLProtocol.install { _ in StubURLProtocol.Reply(200, xml: listing) }
    let items = try await provider.list(root, includeHidden: false)
    XCTAssertEqual(items.map(\.name), keys.filter { !$0.contains("/") })
    for item in items {
      XCTAssertEqual(
        try provider.location(of: item.url).key, item.name, "the listed URL names the same object")
    }
  }

  func testAListingWhoseTokenNeverAdvancesStops() async throws {
    StubURLProtocol.install { _ in StubURLProtocol.Reply(200, xml: S3Tests.page1) }  // always tok1
    let items = try await provider.list(
      root.appendingPathComponent("2026", isDirectory: true), includeHidden: false)
    XCTAssertEqual(StubURLProtocol.requests.count, 2, "a repeated token ends the listing")
    XCTAssertFalse(items.isEmpty)
  }

  /// S3 stops at 10 000 parts: a file larger than that many standard parts
  /// gets larger parts instead of failing at the last one.
  func testPartsGrowSoAnyFileFitsTheirLimit() {
    XCTAssertEqual(S3Client.partSize(for: 1), S3Client.partSize)
    for size: Int64 in [S3Client.partSize * S3Client.maxParts, 200 << 30, 5 << 40] {
      let part = S3Client.partSize(for: size)
      XCTAssertGreaterThanOrEqual(part, S3Client.partSize)
      XCTAssertLessThanOrEqual((size + part - 1) / part, S3Client.maxParts, "\(size) bytes")
    }
  }
}
