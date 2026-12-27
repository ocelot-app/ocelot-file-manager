import XCTest

/// Check → prepare → install against a stubbed site: real archives, real
/// unpacking, a code signature that answers what each test needs.
final class UpdatePipelineTests: XCTestCase {
  private var world: UpdateWorld!

  override func setUpWithError() throws { world = try UpdateWorld() }
  override func tearDown() { world.tearDown() }

  private func publishedFeed(_ version: String = "2.0") async throws -> UpdateFeed {
    try world.publish(version: version, archive: try world.archive(version: version))
    let feed = try await world.pipeline().check()
    return try XCTUnwrap(feed)
  }

  // MARK: Check

  func testANewerVersionIsOffered() async throws {
    let feed = try await publishedFeed("1.0.1")
    XCTAssertEqual(feed.version.description, "1.0.1")
  }

  /// The site tells its own builds from others by the Team ID they send.
  func testTheCheckSendsWhoSignedTheRunningCopy() async throws {
    try world.publish(version: "1.0", archive: Data([1]))
    _ = try await world.pipeline().check()
    XCTAssertEqual(StubURLProtocol.requests.first?.headers["x-ocelot-team"], "TEAM123456")
    world.codeSignature = FakeCodeSignature(installedTeam: nil)
    _ = try await world.pipeline().check()
    XCTAssertEqual(StubURLProtocol.requests.last?.headers["x-ocelot-team"], "none")
  }

  func testTheSameVersionIsNotAnUpdate() async throws {
    try world.publish(version: "1.0", archive: Data([1]))
    let feed = try await world.pipeline().check()
    XCTAssertNil(feed)
  }

  func testAnOlderVersionIsNeverOfferedEvenWhenSigned() async throws {
    try world.publish(version: "0.9", archive: Data([1]))
    let feed = try await world.pipeline(currentVersion: "1.0").check()
    XCTAssertNil(feed, "a downgrade")
  }

  func testAFeedTooLargeToBeOneIsRefused() async throws {
    world.serve([
      UpdateFixtures.feedAddress: Data(repeating: 0x7B, count: UpdateLimits.feedBytes + 1)
    ])
    await assertUpdateError(.feedTooLarge) { try await world.pipeline().check() }
  }

  func testAFeedOfGarbageIsRefused() async throws {
    world.serve([UpdateFixtures.feedAddress: Data(repeating: 0xFF, count: 300)])
    await assertUpdateError(.feedMalformed) { try await world.pipeline().check() }
  }

  func testAFeedWithABrokenSignatureIsRefused() async throws {
    let stranger = UpdateTestSigner()
    world.serve([UpdateFixtures.feedAddress: try stranger.feedFile(UpdateFixtures.fields())])
    await assertUpdateError(.signatureInvalid) { try await world.pipeline().check() }
  }

  // MARK: Prepare

  func testPrepareLeavesAVerifiedAppReadyToInstall() async throws {
    let feed = try await publishedFeed()
    let staged = try await world.pipeline().prepare(feed, progress: { _ in })
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: staged.app), "2.0")
    XCTAssertEqual(world.installedVersion, "1.0", "nothing is installed yet")
  }

  func testAnArchiveThatIsNotTheSignedOneIsRefused() async throws {
    let announced = try world.archive(version: "2.0")
    var served = announced
    served[served.count / 2] ^= 0xFF
    try world.publish(version: "2.0", archive: served, announced: announced)
    let pipeline = try world.pipeline()
    let offered = try await pipeline.check()
    let feed = try XCTUnwrap(offered)
    await assertUpdateError(.archiveChecksumMismatch) {
      try await pipeline.prepare(feed, progress: { _ in })
    }
    XCTAssertEqual(world.stagingLeftovers, [])
  }

  func testATruncatedDownloadIsRefused() async throws {
    let announced = try world.archive(version: "2.0")
    try world.publish(
      version: "2.0", archive: announced.prefix(announced.count / 2), announced: announced)
    let pipeline = try world.pipeline()
    let offered = try await pipeline.check()
    let feed = try XCTUnwrap(offered)
    await assertUpdateError(.archiveSizeMismatch) {
      try await pipeline.prepare(feed, progress: { _ in })
    }
    XCTAssertEqual(world.stagingLeftovers, [])
  }

  func testAnAppSignedByAnotherDeveloperIsRefused() async throws {
    let feed = try await publishedFeed()
    world.codeSignature = FakeCodeSignature(downloadedTeam: "OTHERTEAM1")
    await assertUpdateError(.codeSignatureInvalid) {
      try await world.pipeline().prepare(feed, progress: { _ in })
    }
    XCTAssertEqual(world.stagingLeftovers, [])
    XCTAssertEqual(world.installedVersion, "1.0")
  }

  func testAnArchiveHoldingAnotherVersionThanAnnouncedIsRefused() async throws {
    try world.publish(version: "2.0", archive: try world.archive(version: "1.5"))
    let pipeline = try world.pipeline()
    let offered = try await pipeline.check()
    let feed = try XCTUnwrap(offered)
    await assertUpdateError(.archiveContentUnexpected) {
      try await pipeline.prepare(feed, progress: { _ in })
    }
    XCTAssertEqual(world.stagingLeftovers, [])
  }

  func testAnArchiveHoldingAnotherAppIsRefused() async throws {
    try world.publish(
      version: "2.0", archive: try world.archive(version: "2.0", bundleID: "app.example.other"))
    let pipeline = try world.pipeline()
    let offered = try await pipeline.check()
    let feed = try XCTUnwrap(offered)
    await assertUpdateError(.archiveContentUnexpected) {
      try await pipeline.prepare(feed, progress: { _ in })
    }
  }

  func testACopyNotSignedByTheDeveloperDoesNotInstall() async throws {
    let feed = try await publishedFeed()
    world.codeSignature = FakeCodeSignature(installedTeam: nil)
    let pipeline = try world.pipeline()
    XCTAssertEqual(pipeline.blocker(for: feed), .cannotInstallHere(.notDeveloperBuild))
    await assertUpdateError(.cannotInstallHere(.notDeveloperBuild)) {
      try await pipeline.prepare(feed, progress: { _ in })
    }
    XCTAssertFalse(
      StubURLProtocol.requests.contains { $0.url.absoluteString == UpdateFixtures.archiveAddress },
      "nothing is downloaded for a copy that cannot install it")
  }

  func testAReleaseForANewerSystemIsNotInstalled() async throws {
    let archive = try world.archive(version: "2.0")
    try world.publish(version: "2.0", archive: archive) { $0["minimumSystem"] = "16.0" }
    let pipeline = try world.pipeline()
    let offered = try await pipeline.check()
    let feed = try XCTUnwrap(offered)
    XCTAssertEqual(pipeline.blocker(for: feed), .needsNewerSystem("16.0"))
  }

  // MARK: Install

  func testInstallReplacesTheAppAndKeepsThePreviousOneInTheStagingFolder() async throws {
    let feed = try await publishedFeed()
    let pipeline = try world.pipeline()
    let staged = try await pipeline.prepare(feed, progress: { _ in })
    try pipeline.install(staged)
    XCTAssertEqual(world.installedVersion, "2.0")
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: staged.app), "1.0")
    pipeline.discard(staged)
    XCTAssertEqual(world.stagingLeftovers, [])
  }

  func testAnAppChangedWhileItWaitedIsNotInstalled() async throws {
    let feed = try await publishedFeed()
    let staged = try await world.pipeline().prepare(feed, progress: { _ in })
    // Whoever can write the staging folder swaps in an older, signed build.
    try FileManager.default.removeItem(at: staged.app)
    try UpdateFixtures.makeApp(
      named: staged.app.lastPathComponent, version: "0.5",
      in: staged.app.deletingLastPathComponent(), signed: false)
    XCTAssertThrowsError(try world.pipeline().install(staged)) {
      XCTAssertEqual($0 as? UpdateError, .archiveContentUnexpected)
    }
    XCTAssertEqual(world.installedVersion, "1.0")
  }

  func testASignatureThatNoLongerHoldsStopsTheInstall() async throws {
    let feed = try await publishedFeed()
    let staged = try await world.pipeline().prepare(feed, progress: { _ in })
    world.codeSignature = FakeCodeSignature(downloadedTeam: "OTHERTEAM1")
    XCTAssertThrowsError(try world.pipeline().install(staged)) {
      XCTAssertEqual($0 as? UpdateError, .codeSignatureInvalid)
    }
    XCTAssertEqual(world.installedVersion, "1.0")
  }

  // MARK: Install with an administrator's password

  func testAnAppInAFolderThisAccountMayNotChangeIsOfferedWithAPassword() async throws {
    let feed = try await publishedFeed()
    world.setApplicationsWritable(false)
    let pipeline = try world.pipeline()
    XCTAssertNil(pipeline.blocker(for: feed), "no detour to the download page")
    XCTAssertTrue(pipeline.needsAdministrator)
  }

  func testInstallAsksTheAdministratorToSwapTheVerifiedApp() async throws {
    let administrator = FakeAdministrator()
    world.exchangeAsAdministrator = administrator.standIn
    let feed = try await publishedFeed()
    world.setApplicationsWritable(false)
    let pipeline = try world.pipeline()
    let staged = try await pipeline.prepare(feed, progress: { _ in })
    try pipeline.install(staged)
    XCTAssertEqual(
      administrator.requests,
      [
        .init(
          installed: world.installedApp, new: staged.app, version: feed.version,
          requirement: "\(UpdateFixtures.bundleID) by TEAM123456")
      ], "root checks the app again, against the developer of the running one")
  }

  func testAnAppChangedWhileItWaitedNeverReachesTheAdministrator() async throws {
    let administrator = FakeAdministrator()
    world.exchangeAsAdministrator = administrator.standIn
    let feed = try await publishedFeed()
    let staged = try await world.pipeline().prepare(feed, progress: { _ in })
    world.codeSignature = FakeCodeSignature(downloadedTeam: "OTHERTEAM1")
    world.setApplicationsWritable(false)
    XCTAssertThrowsError(try world.pipeline().install(staged))
    XCTAssertEqual(administrator.requests, [], "no password asked for an app that fails its check")
  }

  func testAWritableAppIsReplacedWithoutAnAdministrator() async throws {
    let administrator = FakeAdministrator()
    world.exchangeAsAdministrator = administrator.standIn
    let feed = try await publishedFeed()
    let pipeline = try world.pipeline()
    XCTAssertFalse(pipeline.needsAdministrator)
    try pipeline.install(try await pipeline.prepare(feed, progress: { _ in }))
    XCTAssertEqual(world.installedVersion, "2.0")
    XCTAssertEqual(administrator.requests, [])
  }
}
