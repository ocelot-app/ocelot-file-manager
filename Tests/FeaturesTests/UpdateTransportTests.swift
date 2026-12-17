import XCTest

/// The updater's requests against the URL stub: what they send, and that
/// they stop at their limits.
final class UpdateTransportTests: XCTestCase {
  private var world: UpdateWorld!
  private let feedURL = URL(string: UpdateFixtures.feedAddress)!
  private let archiveURL = URL(string: UpdateFixtures.archiveAddress)!

  override func setUpWithError() throws { world = try UpdateWorld() }
  override func tearDown() { world.tearDown() }

  private var target: URL { world.root.appendingPathComponent("download.zip") }

  func testTheRequestSaysOnlyTheAppAndSystemVersions() async throws {
    world.serve([UpdateFixtures.feedAddress: Data("feed".utf8)])
    let body = try await world.transport.data(from: feedURL, limit: 100)
    XCTAssertEqual(body, Data("feed".utf8))
    let request = try XCTUnwrap(StubURLProtocol.requests.first)
    XCTAssertEqual(request.method, "GET")
    XCTAssertEqual(request.headers["user-agent"], "OcelotFM/1.0 (macOS 15.0)")
    XCTAssertEqual(request.headers["accept-language"], "en", "not the user's languages")
    XCTAssertNil(request.headers["cookie"])
    XCTAssertNil(request.headers["authorization"])
    XCTAssertEqual(request.url.query, nil, "nothing rides in the address")
  }

  func testTheHeadersAskedForGoWithTheRequest() async throws {
    world.serve([UpdateFixtures.feedAddress: Data("feed".utf8)])
    _ = try await world.transport.data(
      from: feedURL, limit: 100, headers: [UpdateTransport.teamHeader: "ABCDE12345"])
    let request = try XCTUnwrap(StubURLProtocol.requests.first)
    XCTAssertEqual(request.headers["x-ocelot-team"], "ABCDE12345")
  }

  /// The site's own refusal is told apart from any other error status.
  func testTheSitesRefusalOfAnotherBuildIsNamedAsSuch() async {
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(403, headers: ["X-Ocelot-Update": "not-official"])
    }
    await assertUpdateError(.notOfficialBuild) {
      try await world.transport.data(from: feedURL, limit: 100)
    }
    // A firewall's 403 is only an error.
    StubURLProtocol.install { _ in StubURLProtocol.Reply(403) }
    await assertUpdateError(.badStatus(403)) {
      try await world.transport.data(from: feedURL, limit: 100)
    }
  }

  func testABodyOverTheLimitIsRefused() async {
    world.serve([UpdateFixtures.feedAddress: Data(repeating: 1, count: 2_000)])
    await assertUpdateError(.feedTooLarge) {
      try await world.transport.data(from: feedURL, limit: 1_999)
    }
  }

  func testAServerErrorIsReportedAsOne() async {
    await assertUpdateError(.badStatus(404)) {
      try await world.transport.data(from: feedURL, limit: 100)
    }
  }

  func testAnAddressOutsideTheSiteIsNeverAsked() async throws {
    let elsewhere = try XCTUnwrap(URL(string: "https://example.com/open.json"))
    await assertUpdateError(.addressNotAllowed) {
      try await world.transport.data(from: elsewhere, limit: 100)
    }
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
  }

  func testARedirectLeavingTheSiteIsNotFollowed() async {
    StubURLProtocol.install { request in
      request.url.host == "getocelot.app"
        ? StubURLProtocol.Reply(302, headers: ["Location": "https://example.com/open.json"])
        : StubURLProtocol.Reply(200, body: Data("stolen".utf8))
    }
    await assertUpdateError(.addressNotAllowed) {
      try await world.transport.data(from: feedURL, limit: 100)
    }
    XCTAssertFalse(StubURLProtocol.requests.contains { $0.url.host == "example.com" })
  }

  func testARedirectWithinTheSiteIsFollowed() async throws {
    StubURLProtocol.install { request in
      request.url.host == "getocelot.app"
        ? StubURLProtocol.Reply(
          302, headers: ["Location": "https://downloads.getocelot.app/open.json"])
        : StubURLProtocol.Reply(200, body: Data("moved".utf8))
    }
    let body = try await world.transport.data(from: feedURL, limit: 100)
    XCTAssertEqual(body, Data("moved".utf8))
  }

  func testADownloadLandsInTheFileWithItsChecksum() async throws {
    let archive = Data((0..<50_000).map { UInt8($0 % 251) })
    world.serve([UpdateFixtures.archiveAddress: archive])
    let digest = try await world.transport.download(
      from: archiveURL, to: target, size: Int64(archive.count), progress: { _ in })
    XCTAssertEqual(digest, UpdateFixtures.sha256(archive))
    XCTAssertEqual(try Data(contentsOf: target), archive)
  }

  func testADownloadCutShortIsRefusedAndRemoved() async {
    world.serve([UpdateFixtures.archiveAddress: Data(repeating: 2, count: 500)])
    await assertUpdateError(.archiveSizeMismatch) {
      try await world.transport.download(
        from: archiveURL, to: target, size: 1_000, progress: { _ in })
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
  }

  func testADownloadLongerThanAnnouncedIsRefusedAndRemoved() async {
    world.serve([UpdateFixtures.archiveAddress: Data(repeating: 2, count: 5_000)])
    await assertUpdateError(.archiveSizeMismatch) {
      try await world.transport.download(
        from: archiveURL, to: target, size: 1_000, progress: { _ in })
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
  }

  func testCancellingADownloadStopsItAndRemovesTheFile() async throws {
    let serverMayAnswer = DispatchSemaphore(value: 0)
    StubURLProtocol.install { _ in
      serverMayAnswer.wait()
      return StubURLProtocol.Reply(200, body: Data(repeating: 3, count: 1_000))
    }
    let transport = world.transport
    let target = target
    let archiveURL = archiveURL
    let download = Task {
      try await transport.download(from: archiveURL, to: target, size: 1_000, progress: { _ in })
    }
    let asked = await waitUntil { StubURLProtocol.requests.count == 1 }
    XCTAssertTrue(asked)
    download.cancel()
    serverMayAnswer.signal()
    do {
      _ = try await download.value
      XCTFail("a cancelled download returned")
    } catch {
      XCTAssertTrue(error is CancellationError, "\(error)")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
  }
}
