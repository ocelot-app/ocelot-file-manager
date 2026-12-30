import XCTest

/// The updater as the app drives it: the menu command, the schedule, the
/// window's phases, and a whole update from the check to the relaunch.
@MainActor
final class UpdateModelTests: XCTestCase {
  private var world: UpdateWorld!
  private var windowsPresented = 0
  private var relaunched: [(app: URL, leftovers: URL)] = []
  private var models: [UpdateModel] = []

  override func setUp() async throws {
    world = try UpdateWorld()
    windowsPresented = 0
    relaunched = []
  }

  override func tearDown() async throws {
    for model in models { model.retire() }
    models = []
    world.tearDown()
  }

  private var dataFolder: URL { world.root.appendingPathComponent("data", isDirectory: true) }

  private func makeModel(currentVersion: String = "1.0") throws -> UpdateModel {
    let model = UpdateModel(
      pipeline: try world.pipeline(currentVersion: currentVersion),
      store: UpdatePreferencesStore(dataFolder: dataFolder))
    model.timing = UpdateModel.Timing(
      launchDelay: .milliseconds(10), checkInterval: 24 * 60 * 60, pollInterval: .milliseconds(50))
    model.presentWindow = { [weak self] in self?.windowsPresented += 1 }
    model.relaunch = { [weak self] app, leftovers in self?.relaunched.append((app, leftovers)) }
    models.append(model)
    return model
  }

  private func publish(_ version: String = "2.0", signed: Bool = false) throws {
    try world.publish(
      version: version, archive: try world.archive(version: version, signed: signed))
  }

  private var feedRequests: Int {
    StubURLProtocol.requests.filter { $0.url.absoluteString == UpdateFixtures.feedAddress }.count
  }

  private func isAvailable(_ model: UpdateModel) -> Bool {
    if case .available = model.phase { return true }
    return false
  }

  // MARK: After an update

  func testTheFirstLaunchAfterAnUpdateSaysSoOnce() async throws {
    let first = try await makeModel(currentVersion: "0.3.1").noteLaunch()
    XCTAssertNil(first, "a first launch updated nothing")
    let updated = try await makeModel(currentVersion: "0.10.0").noteLaunch()
    XCTAssertTrue(updated?.contains("0.10.0") == true, updated ?? "no notice")
    let again = try await makeModel(currentVersion: "0.10.0").noteLaunch()
    XCTAssertNil(again, "said once")
  }

  func testAnUpdateFromAVersionThatKeptNoRecordIsStillSaid() async throws {
    try await UpdatePreferencesStore(dataFolder: dataFolder).save(
      UpdatePreferences(checksAutomatically: false, lastCheck: Date()))
    let model = try makeModel(currentVersion: "0.3.1")
    let text = await model.noteLaunch()
    XCTAssertTrue(text?.contains("0.3.1") == true, text ?? "no notice")
    let saved = await UpdatePreferencesStore(dataFolder: dataFolder).load()
    XCTAssertEqual(saved.lastRunVersion, "0.3.1")
    XCTAssertFalse(saved.checksAutomatically, "the switch stays as the user left it")
    XCTAssertNotNil(saved.lastCheck)
  }

  func testGoingBackToAnOlderVersionIsNotAnUpdate() async throws {
    _ = try await makeModel(currentVersion: "2.0").noteLaunch()
    let older = try await makeModel(currentVersion: "1.0").noteLaunch()
    XCTAssertNil(older)
    let newer = try await makeModel(currentVersion: "2.0").noteLaunch()
    XCTAssertNotNil(newer, "the older version was the last to run")
  }

  func testARecordThatCannotBeKeptSaysNothing() async throws {
    // A file where the data folder belongs: nothing can be saved there.
    try Data().write(to: dataFolder)
    let store = UpdatePreferencesStore(dataFolder: dataFolder)
    let model = UpdateModel(
      pipeline: try world.pipeline(currentVersion: "2.0"), store: store)
    models.append(model)
    model.setChecksAutomatically(true)
    let text = await model.noteLaunch()
    XCTAssertNil(text, "every launch would say it again")
    XCTAssertNotNil(model.saveError)
  }

  // MARK: The menu command

  func testCheckNowOpensTheWindowAndOffersTheNewVersion() async throws {
    try publish("2.0")
    let model = try makeModel()
    model.checkNow()
    XCTAssertEqual(windowsPresented, 1, "the window opens before the answer")
    XCTAssertEqual(model.phase, .checking)
    await model.work?.value
    guard case .available(let feed) = model.phase else {
      return XCTFail("\(model.phase)")
    }
    XCTAssertEqual(feed.version.description, "2.0")
    XCTAssertEqual(feed.notes, "- One fix\n- Another `fix`")
    XCTAssertNil(model.blocker)
  }

  func testCheckNowSaysSoWhenNothingIsNewer() async throws {
    try publish("1.0")
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    XCTAssertEqual(model.phase, .upToDate)
  }

  func testAFailedCheckTellsTheUserWhy() async throws {
    let model = try makeModel()  // the site answers 404
    model.checkNow()
    await model.work?.value
    guard case .checkFailed(let reason) = model.phase else { return XCTFail("\(model.phase)") }
    XCTAssertFalse(reason.isEmpty)
  }

  func testACopyThatCannotInstallShowsWhyAndNeverDownloads() async throws {
    try publish("2.0")
    world.codeSignature = FakeCodeSignature(installedTeam: nil)
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    XCTAssertTrue(isAvailable(model))
    XCTAssertEqual(model.blocker, InstallBlocker.notDeveloperBuild.explanation)
    model.install()
    XCTAssertTrue(isAvailable(model), "Install does nothing for a copy that cannot install")
    XCTAssertEqual(StubURLProtocol.requests.count, 1, "only the feed was asked for")
  }

  // MARK: The schedule

  func testTheScheduleChecksByItselfAndOpensTheWindowOnlyForANewVersion() async throws {
    try publish("2.0")
    let model = try makeModel()
    model.startSchedule()
    let offered = await waitUntil { self.isAvailable(model) }
    XCTAssertTrue(offered)
    XCTAssertEqual(windowsPresented, 1)
    let saved = await waitUntil { model.pendingSave != nil }
    XCTAssertTrue(saved)
    await model.pendingSave?.value
    let preferences = await UpdatePreferencesStore(dataFolder: dataFolder).load()
    XCTAssertNotNil(preferences.lastCheck, "the next launch knows a check happened")
  }

  func testAScheduledCheckThatFindsNothingStaysSilent() async throws {
    try publish("1.0")
    let model = try makeModel()
    model.startSchedule()
    let asked = await waitUntil { self.feedRequests == 1 }
    XCTAssertTrue(asked)
    await model.work?.value
    XCTAssertEqual(model.phase, .idle)
    XCTAssertEqual(windowsPresented, 0)
    // Several polls later the day is not over: no second request.
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(feedRequests, 1)
  }

  func testAScheduledCheckThatFailsIsSilentAndTriedAgain() async throws {
    let model = try makeModel()  // the site answers 404
    model.startSchedule()
    let retried = await waitUntil { self.feedRequests >= 2 }
    XCTAssertTrue(retried, "a failed check does not count as today's")
    XCTAssertEqual(model.phase, .idle)
    XCTAssertEqual(windowsPresented, 0)
  }

  func testWithTheSwitchOffNothingIsAsked() async throws {
    try publish("2.0")
    try await UpdatePreferencesStore(dataFolder: dataFolder).save(
      UpdatePreferences(checksAutomatically: false))
    let model = try makeModel()
    model.startSchedule()
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    XCTAssertFalse(model.checksAutomatically)
  }

  func testACheckMadeTodayIsNotRepeated() async throws {
    try publish("2.0")
    try await UpdatePreferencesStore(dataFolder: dataFolder).save(
      UpdatePreferences(lastCheck: Date().addingTimeInterval(-60 * 60)))
    let model = try makeModel()
    model.startSchedule()
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
  }

  /// A copy someone else signed: the site says so once, and the schedule
  /// stops asking until the next launch.
  func testACopyTheSiteDoesNotPublishForStopsAskingAfterItsAnswer() async throws {
    world.codeSignature = FakeCodeSignature(installedTeam: "OTHERTEAM1")
    StubURLProtocol.install { _ in
      StubURLProtocol.Reply(403, headers: ["X-Ocelot-Update": "not-official"])
    }
    let model = try makeModel()
    model.startSchedule()
    let asked = await waitUntil { self.feedRequests == 1 }
    XCTAssertTrue(asked)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(feedRequests, 1, "several polls later, no second request")
    XCTAssertEqual(windowsPresented, 0)
    model.checkNow()
    await model.work?.value
    XCTAssertEqual(model.phase, .checkFailed(UpdateError.notOfficialBuild.localizedDescription))
  }

  func testACopyBuiltFromSourceNeverAsksByItself() async throws {
    try publish("2.0")
    world.codeSignature = FakeCodeSignature(installedTeam: nil)
    let model = try makeModel()
    model.startSchedule()
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
  }

  func testTheSwitchIsSavedAndSurvivesALoadThatAnswersLate() async throws {
    let model = try makeModel()
    model.setChecksAutomatically(false)
    await model.load()
    XCTAssertFalse(model.checksAutomatically)
    await model.pendingSave?.value
    XCTAssertNil(model.saveError)
    let saved = await UpdatePreferencesStore(dataFolder: dataFolder).load()
    XCTAssertFalse(saved.checksAutomatically)
  }

  // MARK: Installing

  /// The whole path with the system's own signature check: both apps carry
  /// a valid signature without a developer, which a development build accepts.
  func testInstallDownloadsVerifiesReplacesTheAppAndRelaunches() async throws {
    world.tearDown()
    world = try UpdateWorld(signed: true)
    world.codeSignature = SystemCodeSignature()
    world.acceptsUnsignedBuilds = true
    try publish("2.0", signed: true)
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    XCTAssertNil(model.blocker)
    model.install()
    let done = await waitUntil { self.relaunched.count == 1 }
    XCTAssertTrue(done, "\(model.phase)")
    XCTAssertEqual(world.installedVersion, "2.0")
    XCTAssertEqual(relaunched.first?.app, world.installedApp)
    let leftovers = try XCTUnwrap(relaunched.first?.leftovers)
    XCTAssertEqual(leftovers.deletingLastPathComponent().path, world.stagingRoot.path)
    guard case .installing = model.phase else { return XCTFail("\(model.phase)") }
  }

  func testAReleaseBuildRefusesAnAppWithoutTheDevelopersSignature() async throws {
    world.tearDown()
    world = try UpdateWorld(signed: true)
    // The running copy claims a developer; the download is signed by nobody.
    world.codeSignature = DeveloperClaim()
    try publish("2.0", signed: true)
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    model.install()
    await model.work?.value
    guard case .failed(let reason) = model.phase else { return XCTFail("\(model.phase)") }
    XCTAssertEqual(reason, UpdateError.codeSignatureInvalid.localizedDescription)
    XCTAssertEqual(world.installedVersion, "1.0")
    XCTAssertTrue(relaunched.isEmpty)
    XCTAssertEqual(world.stagingLeftovers, [])
  }

  func testAnAppOfAnotherAccountInstallsWithAnAdministratorsPassword() async throws {
    let administrator = FakeAdministrator()
    world.exchangeAsAdministrator = administrator.standIn
    world.setApplicationsWritable(false)
    try publish("2.0")
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    XCTAssertNil(model.blocker, "Install and Relaunch, not the download page")
    XCTAssertTrue(model.needsAdministrator)
    model.install()
    let done = await waitUntil { self.relaunched.count == 1 }
    XCTAssertTrue(done, "\(model.phase)")
    XCTAssertEqual(administrator.requests.map(\.installed), [world.installedApp])
  }

  func testNoPasswordGivenReturnsToTheOfferAndLeavesNothingBehind() async throws {
    let administrator = FakeAdministrator()
    administrator.setCancels(true)
    world.exchangeAsAdministrator = administrator.standIn
    world.setApplicationsWritable(false)
    try publish("2.0")
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    model.install()
    let back = await waitUntil {
      administrator.requests.count == 1 && self.isAvailable(model)
    }
    XCTAssertTrue(back, "\(model.phase)")
    XCTAssertTrue(relaunched.isEmpty)
    XCTAssertEqual(world.installedVersion, "1.0")
    let cleaned = await waitUntil { self.world.stagingLeftovers.isEmpty }
    XCTAssertTrue(cleaned, "\(world.stagingLeftovers)")
  }

  func testRunningFileOperationsHoldTheInstallUntilTheUserAsksAgain() async throws {
    try publish("2.0")
    let model = try makeModel()
    var busy = true
    model.isBusy = { busy }
    model.checkNow()
    await model.work?.value
    model.install()
    await model.work?.value
    guard case .ready(let staged) = model.phase else { return XCTFail("\(model.phase)") }
    XCTAssertEqual(world.installedVersion, "1.0", "the app is not replaced under a running copy")
    XCTAssertTrue(relaunched.isEmpty)
    model.install()
    XCTAssertEqual(model.phase, .ready(staged), "still busy: still waiting")
    busy = false
    model.install()
    await model.work?.value
    XCTAssertEqual(world.installedVersion, "2.0")
    XCTAssertEqual(relaunched.count, 1)
  }

  func testClosingTheWindowThrowsAWaitingDownloadAway() async throws {
    try publish("2.0")
    let model = try makeModel()
    model.isBusy = { true }
    model.checkNow()
    await model.work?.value
    model.install()
    await model.work?.value
    XCTAssertEqual(world.stagingLeftovers.count, 1)
    model.dismiss()
    XCTAssertEqual(model.phase, .idle)
    let removed = await waitUntil { self.world.stagingLeftovers.isEmpty }
    XCTAssertTrue(removed)
    XCTAssertEqual(world.installedVersion, "1.0")
  }

  func testCancellingMidDownloadReturnsToTheOfferAndLeavesNothingBehind() async throws {
    let archive = try world.archive(version: "2.0")
    let feed = try world.signer.feedFile(UpdateFixtures.fields(version: "2.0", archive: archive))
    let serverMayAnswer = DispatchSemaphore(value: 0)
    StubURLProtocol.install { request in
      guard request.url.absoluteString == UpdateFixtures.archiveAddress else {
        return StubURLProtocol.Reply(200, body: feed)
      }
      serverMayAnswer.wait()
      return StubURLProtocol.Reply(200, body: archive)
    }
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    model.install()
    let downloading = await waitUntil { StubURLProtocol.requests.count == 2 }
    XCTAssertTrue(downloading)
    let download = model.work
    model.cancelDownload()
    serverMayAnswer.signal()
    await download?.value
    XCTAssertTrue(isAvailable(model), "\(model.phase)")
    XCTAssertEqual(world.stagingLeftovers, [])
    XCTAssertEqual(world.installedVersion, "1.0")
    XCTAssertTrue(relaunched.isEmpty)
  }

  func testADownloadThatFailsVerificationEndsInAMessageNotAnInstall() async throws {
    let announced = try world.archive(version: "2.0")
    try world.publish(version: "2.0", archive: announced.dropLast(10), announced: announced)
    let model = try makeModel()
    model.checkNow()
    await model.work?.value
    model.install()
    await model.work?.value
    XCTAssertEqual(model.phase, .failed(UpdateError.archiveSizeMismatch.localizedDescription))
    XCTAssertEqual(world.installedVersion, "1.0")
    XCTAssertTrue(relaunched.isEmpty)
  }

  // MARK: The rest of the app

  func testTheMenuCommandChecksInABuildThatUpdatesItselfAndOpensThePageInOneThatDoesNot() throws {
    let opener = WindowOpener()
    var links: [URL] = []
    var checks = 0
    let registry = CommandRegistry()
    registry.registerAppMenu(windowOpener: opener, openLink: { links.append($0) })
    registry.performAppAction(.checkForUpdates)
    XCTAssertEqual(links, [try XCTUnwrap(AppIdentity.releasesURL)])
    opener.checkForUpdates = { checks += 1 }
    registry.performAppAction(.checkForUpdates)
    XCTAssertEqual(checks, 1)
    XCTAssertEqual(links.count, 1, "no page is opened when the app checks by itself")
  }

  func testReleaseNotesReadAsTheChangelogDoes() {
    let entries = UpdateView.entries(of: "- One fix\n- Another `fix`\n  on two lines")
    XCTAssertEqual(entries.map { String($0.characters) }, ["One fix", "Another fix on two lines"])
  }

  func testTheRequestNamesOnlyTheAppAndSystemVersions() throws {
    let agent = UpdateSetup.userAgent(version: try XCTUnwrap(AppVersion("0.2.0")))
    let system = AppVersion(ProcessInfo.processInfo.operatingSystemVersion)
    XCTAssertEqual(agent, "OcelotFM/0.2.0 (macOS \(system))")
  }
}

/// The running copy is a developer's; downloads are judged by the system.
private struct DeveloperClaim: CodeSignatureChecking {
  func teamID(ofAppAt app: URL) -> String? { "ABCDE12345" }
  func check(appAt app: URL, bundleID: String, teamID: String?) throws {
    try SystemCodeSignature().check(appAt: app, bundleID: bundleID, teamID: teamID)
  }
  func requirement(bundleID: String, teamID: String?) -> String? {
    SystemCodeSignature().requirement(bundleID: bundleID, teamID: teamID)
  }
}
