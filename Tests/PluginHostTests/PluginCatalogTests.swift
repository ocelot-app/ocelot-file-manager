import XCTest

@MainActor
final class PluginCatalogTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private func catalog() -> PluginCatalog {
    PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
  }

  func testManifestFixturesValidMalformedUnknownPermissionAndAPIRange() throws {
    try sandbox.install(
      "ok", manifest: manifestJSON(id: "dev.test.ok", permissions: ["selection.read"]), script: "")
    try sandbox.install("broken", manifest: #"{ "id": "dev.test.broken", "name": "x""#, script: "")
    try sandbox.install(
      "perm", manifest: manifestJSON(id: "dev.test.perm", permissions: ["network.fetch"]),
      script: "")
    try sandbox.install(
      "api", manifest: manifestJSON(id: "dev.test.api", hostMin: "2.0", hostMax: "2"), script: "")
    // sorts after "ok"
    try sandbox.install("zz-dupe", manifest: manifestJSON(id: "dev.test.ok"), script: "")
    try sandbox.install("noentry", manifest: manifestJSON(id: "dev.test.noentry"), script: "")
    try FileManager.default.removeItem(
      at: sandbox.pluginsDir.appendingPathComponent("noentry/main.js"))
    try "junk".write(
      to: sandbox.pluginsDir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8
    )

    let catalog = catalog()
    catalog.scan()
    let byID = Dictionary(
      uniqueKeysWithValues: catalog.plugins.map { ($0.folderURL.lastPathComponent, $0) })
    XCTAssertEqual(byID["ok"]?.status, .ok)
    XCTAssertNil(byID["broken"], "malformed JSON is skipped, not listed")
    guard case .incompatible(let permReason)? = byID["perm"]?.status else {
      return XCTFail("unknown permission → incompatible")
    }
    XCTAssertTrue(permReason.contains("network.fetch"))
    guard case .incompatible(let apiReason)? = byID["api"]?.status else {
      return XCTFail("API mismatch → incompatible")
    }
    XCTAssertTrue(apiReason.contains("host API"))
    guard case .incompatible(let dupeReason)? = byID["zz-dupe"]?.status else {
      return XCTFail("duplicate id → incompatible")
    }
    XCTAssertTrue(dupeReason.contains("duplicate"))
    guard case .incompatible? = byID["noentry"]?.status else {
      return XCTFail("missing entry → incompatible")
    }
    XCTAssertTrue(recorder.logs.contains { $0.contains("broken") }, "junk is logged")
    XCTAssertFalse(byID["ok"]?.isEnabled ?? true, "plugins start disabled")
  }

  /// Both would get one data folder on a volume that does not tell case apart.
  func testAnIdThatDiffersOnlyInCaseIsADuplicate() throws {
    try sandbox.install("a", manifest: manifestJSON(id: "dev.test.notes"), script: "")
    try sandbox.install("b", manifest: manifestJSON(id: "DEV.Test.Notes"), script: "")
    let catalog = catalog()
    catalog.scan()
    let byFolder = Dictionary(
      uniqueKeysWithValues: catalog.plugins.map { ($0.folderURL.lastPathComponent, $0) })
    XCTAssertEqual(byFolder["a"]?.status, .ok)
    guard case .incompatible(let reason)? = byFolder["b"]?.status else {
      return XCTFail("an id that differs only in case → incompatible")
    }
    XCTAssertTrue(reason.contains("duplicate"))
  }

  func testEnableIsPersistedAndIncompatibleCannotBeEnabled() async throws {
    try sandbox.install("ok", manifest: manifestJSON(id: "dev.test.ok"), script: "")
    try sandbox.install(
      "perm", manifest: manifestJSON(id: "dev.test.perm", permissions: ["bogus"]), script: "")
    let first = catalog()
    first.scan()
    first.setEnabled("dev.test.ok", true)
    first.setEnabled("dev.test.perm", true)
    XCTAssertTrue(first.plugins.first { $0.id == "dev.test.ok" }?.isEnabled ?? false)
    XCTAssertFalse(first.plugins.first { $0.id == "dev.test.perm" }?.isEnabled ?? true)
    XCTAssertEqual(first.activeCommands.map(\.declared.id.rawValue), ["t.run"])
    await first.consentsSettled()

    let second = catalog()
    second.scan()
    XCTAssertTrue(
      second.plugins.first { $0.id == "dev.test.ok" }?.isEnabled ?? false,
      "enabled state survives a rescan")
  }

  func testRescanWithDuplicateIDsKeepsTheFirstAndDoesNotTrap() throws {
    try sandbox.install("a-first", manifest: manifestJSON(id: "dev.test.same"), script: "")
    try sandbox.install("b-second", manifest: manifestJSON(id: "dev.test.same"), script: "")
    let catalog = catalog()
    catalog.scan()
    catalog.scan()  // used to trap on Dictionary(uniqueKeysWithValues:)
    XCTAssertEqual(catalog.plugins.count, 2)
    XCTAssertEqual(catalog.plugins[0].status, .ok)
    guard case .incompatible(let reason)? = catalog.plugins.last?.status else {
      return XCTFail("second folder → incompatible")
    }
    XCTAssertTrue(reason.contains("duplicate"))
  }

  func testEntryOutsideThePluginFolderIsIncompatible() throws {
    let escaping = manifestJSON(id: "dev.test.escape").replacingOccurrences(
      of: #""entry": "main.js""#, with: #""entry": "../../bin/sh""#)
    try sandbox.install("escape", manifest: escaping, script: "")
    let catalog = catalog()
    catalog.scan()
    guard case .incompatible(let reason)? = catalog.plugins.first?.status else {
      return XCTFail("expected incompatible")
    }
    XCTAssertTrue(reason.contains("entry"))
  }

  func testNetworkClientSuitsBothTiersAndAppOpenOnlyJavaScript() throws {
    XCTAssertEqual(Permission(string: "network.client"), .networkClient)
    XCTAssertEqual(Permission.networkClient.wireString, "network.client")
    try sandbox.install(
      "js",
      manifest: manifestJSON(
        id: "dev.test.js", permissions: ["network.client", "app.open:com.apple.Terminal"]),
      script: "")
    let process = manifestJSON(
      id: "dev.test.proc", permissions: ["network.client", "app.open:com.apple.Terminal"],
      runtime: "process"
    )
    .replacingOccurrences(of: #""entry": "main.js""#, with: #""entry": "plugin.sh""#)
    let folder = try sandbox.install("proc", manifest: process, script: "")
    let entry = folder.appendingPathComponent("plugin.sh")
    try "#!/bin/sh\n".write(to: entry, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    let catalog = catalog()
    catalog.scan()
    let byID = Dictionary(uniqueKeysWithValues: catalog.plugins.map { ($0.id, $0) })
    XCTAssertEqual(
      byID["dev.test.js"]?.status, .ok,
      "a script's spawned tools may use the network with the grant")
    guard case .incompatible(let reason)? = byID["dev.test.proc"]?.status else {
      return XCTFail("a process has no openInApp call")
    }
    XCTAssertTrue(reason.contains("app.open"))
  }

  func testSelectionIsHiddenFromCommandsWithoutTheGrant() async throws {
    let optionalSelection = #"[{"id":"t.run","title":"Run","availability":{"minSelection":0}}]"#
    try sandbox.install(
      "nogrant", manifest: manifestJSON(id: "dev.test.nogrant", commands: optionalSelection),
      script: "")
    try sandbox.install(
      "grant",
      manifest: manifestJSON(
        id: "dev.test.grant", permissions: ["selection.read"], commands: optionalSelection),
      script: "")
    // minSelection 1 (default)
    try sandbox.install("implied", manifest: manifestJSON(id: "dev.test.implied"), script: "")
    let catalog = catalog()
    let seen = ContextRecorder()
    catalog.runtimeFactory = { manifest, _, _ in
      ContextRecordingRuntime(pluginID: manifest.id, recorder: seen)
    }
    catalog.scan()
    for id in ["dev.test.nogrant", "dev.test.grant", "dev.test.implied"] {
      catalog.setEnabled(id, true)
    }
    let context = CommandContext(selectionPaths: ["/a", "/b"], directoryPath: "/d", paneID: "p")
    for plugin in catalog.plugins {
      let visible = PluginCatalog.contextVisible(
        to: plugin, for: CommandID("t.run"), context: context)
      switch plugin.id {
      case "dev.test.nogrant":
        XCTAssertEqual(visible.selectionPaths, [], "no grant, selection optional → hidden")
      case "dev.test.grant":
        XCTAssertEqual(visible.selectionPaths, ["/a", "/b"], "explicit grant → visible")
      case "dev.test.implied":
        XCTAssertEqual(visible.selectionPaths, ["/a", "/b"], "minSelection ≥ 1 implies the grant")
      default: XCTFail(plugin.id)
      }
      XCTAssertEqual(visible.directoryPath, "/d")
    }
    // All three share the command id; the qualified id names the owner.
    await catalog.execute(qualified("t.run", plugin: "dev.test.nogrant"), context: context)
    XCTAssertEqual(
      seen.contexts.map(\.0), ["dev.test.nogrant"], "dispatch reaches exactly the named runtime")
    XCTAssertEqual(seen.contexts.first?.1.selectionPaths, [], "with that plugin's own visibility")
  }

  func testIDsAreAGrammarNotFreeText() throws {
    XCTAssertTrue(PluginCatalog.isValidID("dev.ocelot.git-status"))
    XCTAssertTrue(PluginCatalog.isValidID("c_1"))
    XCTAssertFalse(PluginCatalog.isValidID("a/b"), "a slash would make qualified ids collide")
    XCTAssertFalse(PluginCatalog.isValidID(".hidden"))
    XCTAssertFalse(PluginCatalog.isValidID("sp ace"))
    XCTAssertFalse(
      PluginCatalog.isValidID(String(repeating: "x", count: PluginCatalog.maxIDLength + 1)))
    XCTAssertFalse(PluginCatalog.isValidID("ünïcode"))
    try sandbox.install("slash", manifest: manifestJSON(id: "dev.test.a/b"), script: "")
    try sandbox.install(
      "cmd",
      manifest: manifestJSON(id: "dev.test.cmd", commands: #"[{"id":"run/here","title":"Run"}]"#),
      script: "")
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    for plugin in catalog.plugins {
      guard case .incompatible(let reason) = plugin.status else {
        return XCTFail("\(plugin.id) loaded")
      }
      XCTAssertTrue(reason.contains("letters, digits"), reason)
    }
  }

  func testAutoDisableSurvivesRescanAndRelaunch() async throws {
    try sandbox.install(
      "bad", manifest: manifestJSON(id: "dev.test.bad"),
      script: """
        ocelot.onCommand("t.run", function () { throw new Error("boom"); });
        """)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    catalog.setEnabled("dev.test.bad", true)
    var notices: [String] = []
    catalog.onNotice = { notices.append($0) }
    for _ in 0..<PluginRecord.maxStrikes {
      await catalog.execute(qualified("t.run", plugin: "dev.test.bad"), context: testContext)
    }
    XCTAssertEqual(catalog.plugins.first?.status, .autoDisabled)
    XCTAssertEqual(notices.count, 1, "the user is told once, on the last strike")
    XCTAssertTrue(
      catalog.plugins.first?.log.contains { $0.contains("strike 3/3") } ?? false)
    catalog.reloadAll()
    XCTAssertEqual(
      catalog.plugins.first?.isEnabled, false, "a rescan does not hand out three fresh strikes")
    let relaunched = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    relaunched.scan()
    XCTAssertEqual(
      relaunched.plugins.first?.isEnabled, false,
      "nor does the next launch: the consent was withdrawn")
    relaunched.setEnabled("dev.test.bad", true)
    XCTAssertEqual(relaunched.plugins.first?.isEnabled, true, "the user can still re-enable it")
  }

  /// Ids are unique within a manifest: a column listed twice would be laid
  /// out twice, and the table cannot place a column past its last slot.
  func testDuplicateCommandOrColumnIdsWithinAManifestAreRefused() throws {
    try sandbox.install(
      "twocols",
      manifest: manifestJSON(id: "dev.test.twocols").replacingOccurrences(
        of: #""entry": "main.js""#,
        with:
          #""entry": "main.js", "columns": [{"id": "c", "title": "One"}, {"id": "c", "title": "Two"}]"#
      ), script: "")
    try sandbox.install(
      "twocmds",
      manifest: manifestJSON(
        id: "dev.test.twocmds",
        commands: #"[{"id":"t.run","title":"Run"},{"id":"t.run","title":"Again"}]"#),
      script: "")
    let catalog = catalog()
    catalog.scan()
    let byID = Dictionary(
      uniqueKeysWithValues: catalog.plugins.map { ($0.folderURL.lastPathComponent, $0) })
    guard case .incompatible(let columns)? = byID["twocols"]?.status else {
      return XCTFail("a repeated column id is incompatible")
    }
    XCTAssertTrue(columns.contains("duplicate column id c"), columns)
    guard case .incompatible(let commands)? = byID["twocmds"]?.status else {
      return XCTFail("a repeated command id is incompatible")
    }
    XCTAssertTrue(commands.contains("duplicate command id t.run"), commands)
  }

  // MARK: Hardening (G4)

  /// Two script errors, then a hang: the third strike disables for good, the
  /// same as any third strike — consent withdrawn, not a "paused" plugin that
  /// a reload would bring back with fresh strikes.
  func testATimeoutAsTheThirdStrikeDisablesForGood() async throws {
    let commands = #"[{"id":"t.fail","title":"Fail"},{"id":"t.hang","title":"Hang"}]"#
    try sandbox.install(
      "p", manifest: manifestJSON(commands: commands),
      script: """
        ocelot.onCommand("t.fail", function () { throw new Error("boom"); });
        ocelot.onCommand("t.hang", function () { var end = Date.now() + 1500; while (Date.now() < end) {} });
        """)
    let catalog = catalog()
    var notices: [String] = []
    catalog.onNotice = { notices.append($0) }
    catalog.scan()
    catalog.setEnabled("dev.test.plugin", true)
    for _ in 0..<2 { await catalog.execute(qualified("t.fail"), context: testContext) }
    XCTAssertEqual(catalog.plugins.first?.strikes, 2)
    PluginCatalog.commandTimeoutOverride = 0.3
    defer { PluginCatalog.commandTimeoutOverride = nil }
    await catalog.execute(qualified("t.hang"), context: testContext)
    XCTAssertEqual(catalog.plugins.first?.status, .autoDisabled)
    XCTAssertEqual(notices.last, "Plugin “Test” was disabled after repeated errors.", "\(notices)")
    catalog.scan()
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false, "the consent was withdrawn")
  }

  func testManifestsAreBoundedInCountsTitlesAndWidths() throws {
    let many =
      "["
      + (0...ManifestLimits.maxCommands).map { #"{"id":"c\#($0)","title":"C"}"# }
      .joined(separator: ",") + "]"
    try sandbox.install(
      "many", manifest: manifestJSON(id: "dev.test.many", commands: many), script: "")
    let longTitle = String(repeating: "x", count: ManifestLimits.maxTitleLength + 1)
    try sandbox.install(
      "title",
      manifest: manifestJSON(
        id: "dev.test.title", commands: #"[{"id":"c","title":"\#(longTitle)"}]"#),
      script: "")
    try sandbox.install(
      "wide",
      manifest: manifestJSON(id: "dev.test.wide").replacingOccurrences(
        of: #""entry": "main.js""#,
        with: #""entry": "main.js", "columns": [{"id": "c", "title": "C", "width": 5000}]"#),
      script: "")
    let catalog = catalog()
    catalog.scan()
    func reason(_ folder: String) -> String {
      guard
        case .incompatible(let reason)? =
          catalog.plugins.first(where: { $0.folderURL.lastPathComponent == folder })?.status
      else { return "compatible" }
      return reason
    }
    XCTAssertTrue(reason("many").contains("more than \(ManifestLimits.maxCommands) commands"))
    XCTAssertTrue(reason("title").contains("title longer"), reason("title"))
    XCTAssertTrue(reason("wide").contains("width must be"), reason("wide"))
  }

  /// A plugin disabled while a call was on its way gets no fresh runtime.
  func testADisabledPluginIsNotGivenARuntime() async throws {
    try sandbox.install("p", manifest: manifestJSON(), script: "")
    let catalog = catalog()
    let made = LockedCounter()
    catalog.runtimeFactory = { _, _, _ in
      made.increment()
      return CountingRuntime()
    }
    catalog.scan()
    let plugin = try XCTUnwrap(catalog.plugins.first)
    let answer = await catalog.dispatch(to: plugin, base: 1, what: "probe") { _ in 1 }
    XCTAssertNil(answer)
    XCTAssertEqual(made.value, 0)
  }

  /// A link in the Plugins folder to a plugin elsewhere is not a plugin:
  /// what runs must live inside Plugins, where the user put it.
  func testAPluginFolderThatIsALinkIsSkipped() throws {
    let installed = try sandbox.install(
      "real", manifest: manifestJSON(id: "dev.test.linked"), script: "")
    let outside = sandbox.root.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.moveItem(at: installed, to: outside)
    try FileManager.default.createSymbolicLink(
      at: sandbox.pluginsDir.appendingPathComponent("linked"), withDestinationURL: outside)
    let catalog = catalog()
    catalog.scan()
    XCTAssertTrue(catalog.plugins.isEmpty, "\(catalog.plugins.map(\.id))")
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("linked") && $0.contains("not a plugin folder") })
  }

  func testAnEntryThatIsALinkIsRefusedAndStrayFilesAreLogged() throws {
    let folder = try sandbox.install("linked", manifest: manifestJSON(), script: "")
    let entry = folder.appendingPathComponent("main.js")
    let real = try sandbox.file("elsewhere.js", "ocelot.log('info', 'x');")
    try FileManager.default.removeItem(at: entry)
    try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: real)
    try "x".write(
      to: sandbox.pluginsDir.appendingPathComponent("stray.txt"), atomically: true, encoding: .utf8)
    let catalog = catalog()
    catalog.scan()
    guard case .incompatible(let reason)? = catalog.plugins.first?.status else {
      return XCTFail("a linked entry is incompatible")
    }
    XCTAssertTrue(reason.contains("not a link"), reason)
    XCTAssertTrue(recorder.logs.contains { $0.contains("skipped stray.txt: not a plugin folder") })
  }

  func testASkippedFolderKeepsItsReasonUntilItIsFixed() throws {
    let folder = try sandbox.install(
      "broken", manifest: #"{ "id": "dev.test.broken", "name": "x""#, script: "")
    // An unknown placement is a decoding failure, not an incompatible record.
    try sandbox.install(
      "badtype",
      manifest: manifestJSON(
        id: "dev.test.badtype", commands: #"[{"id":"t.run","title":"Run","placement":"dock"}]"#),
      script: "")
    let catalog = catalog()
    catalog.scan()
    XCTAssertTrue(catalog.plugins.isEmpty, "\(catalog.plugins.map(\.id))")
    XCTAssertEqual(catalog.catalogLog.count, 2, "\(catalog.catalogLog)")
    XCTAssertTrue(catalog.catalogLog.contains { $0.contains("skipped broken: malformed manifest") })
    XCTAssertTrue(catalog.catalogLog.contains { $0.contains("skipped badtype") })

    try manifestJSON(id: "dev.test.broken").write(
      to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: sandbox.pluginsDir.appendingPathComponent("badtype"))
    catalog.reloadAll()
    XCTAssertEqual(catalog.plugins.map(\.id), ["dev.test.broken"])
    XCTAssertEqual(catalog.catalogLog, [], "a fixed folder leaves no stale reason")
  }

  func testInvalidTriggersMakeTheManifestIncompatible() throws {
    for bad in [#"["../outside"]"#, #"["/etc/hosts"]"#, #"["a","b","c","d","e"]"#] {
      let manifest = manifestJSON(id: "dev.test.bad\(abs(bad.hashValue))", permissions: [])
        .replacingOccurrences(
          of: #""entry": "main.js""#,
          with:
            #""columns": [{"id": "c", "title": "C", "refreshWhenChanged": \#(bad)}], "entry": "main.js""#
        )
      let parsed = try PluginManifest.decode(Data(manifest.utf8))
      let reason = PluginCatalog.validate(parsed, folder: nil, seen: [])
      XCTAssertNotNil(reason, bad)
      XCTAssertTrue(reason?.contains("refreshWhenChanged") == true, reason ?? "")
    }
  }
}

final class ContextRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var contexts: [(String, CommandContext)] = []
  func record(_ id: String, _ context: CommandContext) {
    lock.lock()
    contexts.append((id, context))
    lock.unlock()
  }
}

final class ContextRecordingRuntime: PluginRuntime, @unchecked Sendable {
  let pluginID: String
  let recorder: ContextRecorder
  init(pluginID: String, recorder: ContextRecorder) {
    self.pluginID = pluginID
    self.recorder = recorder
  }
  func execute(_ command: CommandID, context: CommandContext) async throws {
    recorder.record(pluginID, context)
  }
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  { [:] }
  func deactivate() async {}
}

/// Counts calls from any thread.
final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var count = 0
  func increment() {
    lock.lock()
    count += 1
    lock.unlock()
  }
  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
}
