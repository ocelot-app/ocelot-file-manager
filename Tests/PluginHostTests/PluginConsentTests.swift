import XCTest

/// Consents cover the plugin's files and are signed (PLUGINS.md §4).
@MainActor
final class PluginConsentTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private let notifying = #"ocelot.onCommand("t.run", function () { ocelot.notify("ran", ""); });"#

  private func catalog(key: ConsentKeySource? = nil) -> PluginCatalog {
    PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: key ?? sandbox.consentKey)
  }

  private func fingerprint(_ folder: URL, entry: String = "main.js") throws -> String {
    try PluginContentFingerprint.compute(folder: folder, entry: entry)
  }

  private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  // MARK: The fingerprint

  func testAnyChangeToThePluginsFilesChangesTheFingerprint() throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: "1")
    let original = try fingerprint(folder)
    XCTAssertEqual(try fingerprint(folder), original, "the same files, the same hash")

    try write("2", to: folder.appendingPathComponent("main.js"))
    XCTAssertNotEqual(try fingerprint(folder), original, "an edited script")
    try write("1", to: folder.appendingPathComponent("main.js"))
    XCTAssertEqual(try fingerprint(folder), original)

    let extra = folder.appendingPathComponent("lib/extra.js")
    try write("x", to: extra)
    let withExtra = try fingerprint(folder)
    XCTAssertNotEqual(withExtra, original, "an added file")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extra.path)
    XCTAssertNotEqual(try fingerprint(folder), withExtra, "a file made executable")
    try FileManager.default.removeItem(at: extra.deletingLastPathComponent())
    XCTAssertEqual(try fingerprint(folder), original)
  }

  /// Hidden names are not part of a plugin (Install Plugin… leaves them out):
  /// Finder writing `.DS_Store` while the user looks at the folder must not
  /// turn the plugin off.
  func testFinderMetadataAndHiddenFilesAreNotPartOfThePlugin() throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: "1")
    let original = try fingerprint(folder)
    try write("finder", to: folder.appendingPathComponent(".DS_Store"))
    try write("ref", to: folder.appendingPathComponent(".git/HEAD"))
    XCTAssertEqual(try fingerprint(folder), original)
  }

  func testAHiddenEntryIsStillCovered() throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: "")
    let entry = folder.appendingPathComponent(".main.js")
    try write("1", to: entry)
    let original = try fingerprint(folder, entry: ".main.js")
    try write("2", to: entry)
    XCTAssertNotEqual(try fingerprint(folder, entry: ".main.js"), original)
  }

  func testALinkIsRecordedByWhereItPointsNeverFollowed() throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: "")
    let outside = try sandbox.file("outside.js", "1")
    let other = try sandbox.file("other.js", "1")
    let link = folder.appendingPathComponent("lib.js")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    let original = try fingerprint(folder)
    try write("2", to: outside)
    XCTAssertEqual(try fingerprint(folder), original, "the file it points to is not read")
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    XCTAssertNotEqual(try fingerprint(folder), original, "pointing elsewhere is a change")
  }

  func testAFolderOverTheInstallersLimitsIsRefused() throws {
    let many = try sandbox.install("many", manifest: manifestJSON(), script: "")
    for index in 0..<PluginInstaller.maxFiles {
      try write("", to: many.appendingPathComponent("f\(index)"))
    }
    XCTAssertThrowsError(try fingerprint(many)) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .tooManyFiles)
    }

    let large = try sandbox.install("large", manifest: manifestJSON(), script: "")
    let big = large.appendingPathComponent("big.bin")
    XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: UInt64(PluginInstaller.maxBytes) + 1)  // sparse: instant
    try handle.close()
    XCTAssertThrowsError(try fingerprint(large)) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .tooLarge)
    }

    let deep = try sandbox.install("deep", manifest: manifestJSON(), script: "")
    let levels = (0...PluginInstaller.maxDepth).map { "d\($0)" }.joined(separator: "/")
    try write("", to: deep.appendingPathComponent(levels + "/f"))
    XCTAssertThrowsError(try fingerprint(deep)) { error in
      guard case .tooDeep = error as? PluginInstaller.Failure else {
        return XCTFail("\(error)")
      }
    }
  }

  /// A FIFO would block whoever reads it: refused, never opened.
  func testAFIFOIsRefusedWithoutBeingRead() throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: "")
    XCTAssertEqual(mkfifo(folder.appendingPathComponent("pipe").path, 0o644), 0)
    XCTAssertThrowsError(try fingerprint(folder)) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .unsupported("pipe"))
    }
  }

  // MARK: The catalog

  func testChangedFilesTurnThePluginOffUntilItIsTurnedOnAgain() async throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: notifying)
    let catalog = catalog()
    catalog.scan()
    catalog.setEnabled("dev.test.plugin", true)
    await catalog.execute(qualified("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["ran: "])

    try write(notifying + "\n// changed", to: folder.appendingPathComponent("main.js"))
    let relaunched = self.catalog()
    relaunched.scan()
    let off = await waitUntil { relaunched.plugins.first?.reconsent == .filesChanged }
    XCTAssertTrue(off, "the scan notices without waiting for a call")
    XCTAssertEqual(relaunched.plugins.first?.isEnabled, false)
    await relaunched.execute(qualified("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["ran: "], "the changed files did not run")

    relaunched.setEnabled("dev.test.plugin", true)
    XCTAssertNil(relaunched.plugins.first?.reconsent)
    await relaunched.execute(qualified("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["ran: ", "ran: "], "turned on again, the new files run")
  }

  /// Release builds watch no Plugins folder: the files are checked again
  /// whenever a runtime is about to start.
  func testFilesSwappedAfterTheScanDoNotStartARuntime() async throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: notifying)
    let catalog = catalog()
    catalog.scan()
    catalog.setEnabled("dev.test.plugin", true)
    await catalog.consentsSettled()
    try write(#"ocelot.notify("swapped", "");"#, to: folder.appendingPathComponent("main.js"))
    await catalog.execute(qualified("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, [], "nothing of the swapped script ran")
    XCTAssertEqual(catalog.plugins.first?.reconsent, .filesChanged)
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false)
  }

  /// Another program running as the user can write the consent file, and
  /// can hash the plugin as the host does; without Ocelot's key it still
  /// enables nothing.
  func testAConsentFileWrittenWithoutTheKeyEnablesNothing() async throws {
    let folder = try sandbox.install(
      "p", manifest: manifestJSON(permissions: ["process.spawn:sh"]), script: notifying)
    let forged = PluginConsent(permissions: "process.spawn:sh", content: try fingerprint(folder))
    let store = PluginConsentStore(pluginsDirectory: sandbox.pluginsDir)
    try store.save(["dev.test.plugin": forged], key: Data(repeating: 7, count: 32))
    let catalog = catalog()
    catalog.scan()
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false)
    XCTAssertTrue(
      catalog.catalogLog.contains { $0.contains("not signed") }, "\(catalog.catalogLog)")
    await catalog.execute(qualified("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, [])
  }

  func testASignatureCoversEveryConsent() throws {
    let key = Data(repeating: 1, count: 32)
    let store = PluginConsentStore(pluginsDirectory: sandbox.pluginsDir)
    try store.save(["a": PluginConsent(permissions: "", content: "x")], key: key)
    XCTAssertEqual(try store.load(key: key), ["a": PluginConsent(permissions: "", content: "x")])
    let text = try String(contentsOf: store.fileURL, encoding: .utf8)
    try text.replacingOccurrences(of: "\"x\"", with: "\"y\"").write(
      to: store.fileURL, atomically: true, encoding: .utf8)
    XCTAssertThrowsError(try store.load(key: key)) { error in
      XCTAssertEqual(error as? PluginConsentStore.Problem, .notSigned)
    }
    XCTAssertThrowsError(try store.load(key: nil), "no key: nothing can be trusted")
  }

  /// Without a key (the Keychain refused) a plugin can be turned on for this
  /// launch, but the consent is not kept, and the next launch starts it off.
  func testWithoutAKeyNoConsentOutlivesTheLaunch() async throws {
    try sandbox.install("p", manifest: manifestJSON(), script: notifying)
    let catalog = catalog(key: .unavailable)
    catalog.scan()
    catalog.setEnabled("dev.test.plugin", true)
    await catalog.execute(qualified("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["ran: "])
    XCTAssertTrue(catalog.catalogLog.contains { $0.contains("could not save") })
    let relaunched = self.catalog(key: .unavailable)
    relaunched.scan()
    XCTAssertEqual(relaunched.plugins.first?.isEnabled, false)
  }

  /// Someone who never turns a plugin on never meets a Keychain prompt; the
  /// first consent reads or makes the key off the main thread.
  func testTheKeychainIsNotAskedUntilAPluginIsTurnedOn() async throws {
    try sandbox.install("p", manifest: manifestJSON(), script: notifying)
    let keychain = KeychainCalls()
    let catalog = catalog(key: keychain.source)
    await catalog.loadConsentKey()
    catalog.scan()
    catalog.setEnabled("dev.test.plugin", false)
    XCTAssertEqual(keychain.calls, 0)
    catalog.setEnabled("dev.test.plugin", true)
    await catalog.consentsSettled()
    XCTAssertGreaterThan(keychain.calls, 0)
    XCTAssertFalse(keychain.onMainThread, "the Keychain may ask the user: never on the main thread")
    let relaunched = self.catalog(key: keychain.source)
    await relaunched.loadConsentKey()
    relaunched.scan()
    XCTAssertEqual(relaunched.plugins.first?.isEnabled, true)
  }

  func testAPluginOverTheLimitsIsListedWithTheReason() async throws {
    let folder = try sandbox.install("p", manifest: manifestJSON(), script: "")
    for index in 0..<PluginInstaller.maxFiles {
      try write("", to: folder.appendingPathComponent("f\(index)"))
    }
    let catalog = catalog()
    catalog.scan()
    let refused = await waitUntil {
      if case .incompatible = catalog.plugins.first?.status { return true }
      return false
    }
    XCTAssertTrue(refused)
    guard case .incompatible(let reason) = catalog.plugins.first?.status else { return }
    XCTAssertTrue(reason.contains("files"), reason)
  }

  func testConsentIsInvalidatedWhenPermissionsChange() async throws {
    try sandbox.install(
      "p", manifest: manifestJSON(id: "dev.test.p", permissions: ["openURL"]), script: "")
    let first = catalog()
    first.scan()
    first.setEnabled("dev.test.p", true)
    XCTAssertTrue(first.plugins.first?.isEnabled ?? false)
    await first.consentsSettled()

    try sandbox.install(
      "p", manifest: manifestJSON(id: "dev.test.p", permissions: ["openURL", "process.spawn:sh"]),
      script: "")
    let second = catalog()
    second.scan()
    let plugin = try XCTUnwrap(second.plugins.first)
    XCTAssertFalse(plugin.isEnabled, "new permissions need a new consent")
    XCTAssertEqual(plugin.status, .ok)
    XCTAssertTrue(plugin.log.contains { $0.contains("permissions changed") })
    XCTAssertEqual(plugin.reconsent, .permissionsChanged, "Settings says why it is off")
    second.setEnabled("dev.test.p", true)
    XCTAssertTrue(second.plugins.first?.isEnabled ?? false)
  }

  func testConsentsLiveInAFileNoPluginMayWrite() async throws {
    try sandbox.install("ok", manifest: manifestJSON(id: "dev.test.ok"), script: "")
    let first = catalog()
    first.scan()
    first.setEnabled("dev.test.ok", true)
    await first.consentsSettled()
    let file = first.consentFileURL
    XCTAssertEqual(
      file, sandbox.root.appendingPathComponent(PluginConsentStore.fileName),
      "beside the Plugins folder")
    XCTAssertFalse(file.path.contains("/PluginData/"), "outside every plugin's writable folders")
    XCTAssertFalse(file.path.contains("/Plugins/"))
    let stored = try storedConsents()
    XCTAssertEqual(stored.keys.sorted(), ["dev.test.ok"])
    XCTAssertEqual(stored["dev.test.ok"]?.permissions, "", "no permissions here")
    let second = catalog()
    second.scan()
    XCTAssertTrue(second.plugins.first?.isEnabled ?? false)
  }

  private func storedConsents() throws -> [String: PluginConsent] {
    guard let key = try sandbox.consentKey.load() else { throw XCTSkip("no key") }
    return try PluginConsentStore(pluginsDirectory: sandbox.pluginsDir).load(key: key)
  }

  /// A change of bundle id moves the preferences and the caches, but not this:
  /// consents given under the old id still hold.
  func testConsentsFollowTheDataFolderNotTheBundleID() {
    let file = PluginConsentStore(pluginsDirectory: PluginCatalog.defaultDirectory).fileURL
    XCTAssertEqual(file.deletingLastPathComponent(), PersistenceService.dataFolderURL)
    XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, AppIdentity.systemName)
  }

  func testADamagedConsentFileDisablesEverythingAndIsReplacedOnTheNextConsent() async throws {
    try sandbox.install("ok", manifest: manifestJSON(id: "dev.test.ok"), script: "")
    let file = sandbox.root.appendingPathComponent(PluginConsentStore.fileName)
    try Data("{\"dev.test.ok\": ".utf8).write(to: file)
    let catalog = catalog()
    catalog.scan()
    XCTAssertFalse(
      catalog.plugins.first?.isEnabled ?? true, "a damaged file never enables a plugin")
    XCTAssertTrue(recorder.logs.contains { $0.contains("damaged") })
    // A file from before consents were signed is damaged in the same way.
    try JSONEncoder().encode(["dev.test.ok": ""]).write(to: file)
    let afterUpdate = self.catalog()
    afterUpdate.scan()
    XCTAssertEqual(afterUpdate.plugins.first?.isEnabled, false)
    XCTAssertTrue(afterUpdate.catalogLog.contains { $0.contains("damaged") })
    catalog.setEnabled("dev.test.ok", true)
    await catalog.consentsSettled()
    XCTAssertEqual(try storedConsents().keys.sorted(), ["dev.test.ok"])
    try Data(count: PluginConsentStore.maxBytes + 1).write(to: file)
    XCTAssertThrowsError(
      try PluginConsentStore(pluginsDirectory: sandbox.pluginsDir).load(key: Data(count: 32)),
      "oversized is damaged too")
  }
}

/// A key source that counts its calls and notes the thread they come on.
private final class KeychainCalls: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var count = 0
  private var sawMainThread = false
  private let key = Data(repeating: 3, count: 32)

  var calls: Int { locked { count } }
  var onMainThread: Bool { locked { sawMainThread } }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  private func record() {
    let main = Thread.isMainThread
    locked {
      count += 1
      sawMainThread = sawMainThread || main
    }
  }

  var source: ConsentKeySource {
    ConsentKeySource(
      load: { [self] in
        record()
        return key
      },
      create: { [self] in
        record()
        return key
      })
  }
}
