import XCTest

@MainActor
final class ProcessPluginRuntimeTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() {
    PluginCatalog.commandTimeoutOverride = nil
    sandbox.tearDown()
  }

  private let processManifest = manifestJSON(id: "dev.test.proc", runtime: "process")
    .replacingOccurrences(of: #""entry": "main.js""#, with: #""entry": "plugin.sh""#)

  @discardableResult
  private func install(script: String, executable: Bool = true) throws -> URL {
    let dir = try sandbox.install("proc", manifest: processManifest, script: "")
    let entry = dir.appendingPathComponent("plugin.sh")
    try script.write(to: entry, atomically: true, encoding: .utf8)
    if executable {
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    }
    return dir
  }

  private func catalog(
    initializeTimeout: TimeInterval = 5,
    sandboxLauncherPath: String = PluginSeatbelt.launcherPath
  ) -> PluginCatalog {
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    let environment = RuntimeEnvironment(
      temporaryRoot: sandbox.temporaryRoot, sandboxLauncherPath: sandboxLauncherPath,
      initializeTimeout: initializeTimeout)
    catalog.runtimeFactory = { manifest, folder, services in
      ProcessPluginRuntime(
        manifest: manifest, folderURL: folder, services: services, environment: environment)
    }
    catalog.scan()
    catalog.setEnabled("dev.test.proc", true)
    return catalog
  }

  func testEndToEndExecuteWithNotifyAndStderr() async throws {
    try install(script: rpcResponderScript())
    let catalog = catalog()
    XCTAssertEqual(catalog.plugins.first?.status, .ok)
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    _ = await waitUntil { self.recorder.logs.contains { $0.contains("stderr chatter") } }
    XCTAssertEqual(recorder.notices, ["Fixture: hello"])
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("stderr chatter") }, "stderr lines reach the plugin log")
    XCTAssertEqual(catalog.plugins.first?.status, .ok)
    XCTAssertEqual(catalog.plugins.first?.strikes, 0)
    catalog.shutdownAll()
  }

  /// `notify` may carry a level; a missing or unknown one is information.
  func testANotifyCarriesItsLevelAndAnUnknownOneIsInformation() async throws {
    try install(
      script: rpcResponderScript(
        onExecute: #"""
          send '{"method":"notify","params":{"title":"Fixture","body":"warned","level":"warning"}}'
          send '{"method":"notify","params":{"title":"Fixture","body":"odd","level":"loud"}}'
          """#))
    let catalog = catalog()
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    let all = await waitUntil { self.recorder.notices.count == 3 }
    XCTAssertTrue(all, "\(recorder.notices)")
    XCTAssertEqual(recorder.notices, ["Fixture: warned", "Fixture: odd", "Fixture: hello"])
    XCTAssertEqual(recorder.noticeLevels, [.warning, .info, .info])
    XCTAssertEqual(recorder.noticePlugins, ["Test", "Test", "Test"], "the manifest's name")
    catalog.shutdownAll()
  }

  func testRelaunchAfterTheProcessExits() async throws {
    try install(script: rpcResponderScript(exitAfterExecute: true))
    let catalog = catalog()
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    let exited = await waitUntil {
      self.recorder.logs.contains { $0.contains("process exited") }
    }
    XCTAssertTrue(exited, "the child exits after its first answer")
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    let relaunched = await waitUntil { self.recorder.notices.count == 2 }
    XCTAssertTrue(relaunched, "second call relaunched the worker transparently")
    XCTAssertEqual(catalog.plugins.first?.status, .ok)
    catalog.shutdownAll()
  }

  /// A worker that crashed is started again on the next call; files swapped
  /// while it was down must not be what starts.
  func testARelaunchRunsOnlyTheConsentedFiles() async throws {
    let folder = try install(script: rpcResponderScript(exitAfterExecute: true))
    let catalog = catalog()
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    let exited = await waitUntil {
      self.recorder.logs.contains { $0.contains("process exited") }
    }
    XCTAssertTrue(exited)
    XCTAssertNotNil(catalog.plugins.first?.runtime, "the runtime stays, only its worker is gone")
    try (rpcResponderScript() + "\n# swapped\n").write(
      to: folder.appendingPathComponent("plugin.sh"), atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("plugin.sh").path)

    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    XCTAssertEqual(recorder.notices, ["Fixture: hello"], "the swapped script never ran")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.reconsent, .filesChanged)
    XCTAssertFalse(plugin.isEnabled)
    XCTAssertEqual(plugin.strikes, 0, "not the plugin's fault")
    catalog.shutdownAll()
  }

  func testTimeoutTerminatesStrikesAndAutoDisablesWithoutHangingTheHost() async throws {
    try install(script: "#!/bin/sh\nexec sleep 999\n")
    PluginCatalog.commandTimeoutOverride = 0.3
    let catalog = catalog(initializeTimeout: 0.2)
    var notices: [String] = []
    catalog.onNotice = { notices.append($0) }
    let t0 = Date()
    for _ in 0..<3 {
      await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    }
    XCTAssertLessThan(Date().timeIntervalSince(t0), 3.0, "each attempt stops at its deadline")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(
      plugin.status, .autoDisabled, "tier B strikes (and relaunches) instead of going unresponsive")
    XCTAssertEqual(plugin.strikes, 3)
    XCTAssertEqual(notices.count, 1)
    XCTAssertTrue(recorder.logs.contains { $0.contains("terminating") })
    let killed = await waitUntil {
      self.recorder.logs.contains { $0.contains("process exited") }
    }
    XCTAssertTrue(killed, "the worker was killed: \(recorder.logs)")
  }

  /// `trap '' TERM`: a worker that ignores the polite signal is killed after
  /// the grace, together with what it started.
  func testAWorkerThatIgnoresSIGTERMIsKilledWithItsChildren() async throws {
    let tag = "8\(Int.random(in: 100...999))"
    try install(
      script: rpcResponderScript(onExecute: "sleep 6\(tag) & wait").replacingOccurrences(
        of: "#!/bin/sh\n", with: "#!/bin/sh\ntrap '' TERM\n"))
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.temporaryRoot = sandbox.temporaryRoot
    catalog.scan()
    catalog.setEnabled("dev.test.proc", true)
    await withTimeoutOverride(0.5) {
      await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    }
    let gone = await waitUntil { processes(matching: "sleep 6\(tag)$").isEmpty }
    XCTAssertTrue(gone, "the sleeper started by a TERM-ignoring worker is gone after the kill")
    XCTAssertNotNil(recorder.logs.first { $0.contains("timed out") }, "\(recorder.logs)")
  }

  func testAProcessPluginInvalidatesItsOwnColumnOutsideColumnCalls() async throws {
    let manifest = processManifest.replacingOccurrences(
      of: #""entry": "plugin.sh""#,
      with: #""columns": [{"id": "c", "title": "C"}], "entry": "plugin.sh""#)
    let dir = try sandbox.install("proc", manifest: manifest, script: "")
    let invalidate =
      #"send "{\"method\":\"invalidateColumn\",\"params\":{\"column\":\"c\",\"paths\":[\"/a\"]}}""#
    let script = rpcResponderScript(onExecute: invalidate)
      .replacingOccurrences(
        of: "shutdown) exit 0 ;;", with: "columnValues) \(invalidate) ;;\n      shutdown) exit 0 ;;"
      )
    let entry = dir.appendingPathComponent("plugin.sh")
    try script.write(to: entry, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    let rt = ProcessPluginRuntime(
      manifest: try PluginManifest.decode(Data(manifest.utf8)), folderURL: dir,
      services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    _ = try await rt.columnValues(ColumnID("c"), paths: ["/a"], context: testContext)
    let ignored = await waitUntil {
      self.recorder.logs.contains { $0.contains("invalidateColumn ignored during a column call") }
    }
    XCTAssertTrue(ignored, "\(recorder.logs)")
    XCTAssertTrue(recorder.invalidations.isEmpty)
    try await rt.execute(CommandID("t.run"), context: testContext)
    let arrived = await waitUntil { !self.recorder.invalidations.isEmpty }
    XCTAssertTrue(arrived)
    XCTAssertEqual(recorder.invalidations.first?.1, "c")
    XCTAssertEqual(recorder.invalidations.first?.2, ["/a"])
    await rt.deactivate()
  }

  func testNotifyOutsideACommandIsIgnored() async throws {
    try install(
      script: rpcResponderScript().replacingOccurrences(
        of: "shutdown) exit 0 ;;",
        with: "columnValues) notify fromcolumn ;;\n      shutdown) exit 0 ;;"))
    let manifest = try PluginManifest.decode(Data(processManifest.utf8))
    let rt = ProcessPluginRuntime(
      manifest: manifest, folderURL: sandbox.pluginsDir.appendingPathComponent("proc"),
      services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    _ = try await rt.columnValues(ColumnID("c"), paths: ["/a"], context: testContext)
    _ = await waitUntil(.seconds(2)) {
      self.recorder.logs.contains { $0.contains("notify ignored") }
    }
    XCTAssertFalse(recorder.notices.contains { $0.contains("fromcolumn") }, "\(recorder.notices)")
    XCTAssertNotNil(
      recorder.logs.first { $0.contains("notify ignored: not during a command") },
      "\(recorder.logs)")
    await rt.deactivate()
  }

  func testConfinedPluginReadsTheSelectionButWritesOnlyItsOwnFolders() async throws {
    let selected = try sandbox.file("selected.txt", "selectedcontents")
    let outside = sandbox.root.appendingPathComponent("outside.txt")
    // JSONEncoder escapes "/" as "\/" in the request body.
    let pluginFolder = try install(
      script: rpcResponderScript(
        onExecute: #"""
          path=$(printf '%s' "$body" | sed -n 's/.*"selectionPaths":\["\([^"]*\)".*/\1/p' | sed 's#\\/#/#g')
          notify "$(cat "$path")"
          touch "$OCELOT_PLUGIN_DATA/data-marker" "$TMPDIR/tmp-marker"
          touch "\#(outside.path)" "./folder-marker" 2>/dev/null
          """#))
    let catalog = catalog()
    let context = CommandContext(
      selectionPaths: [selected.path], directoryPath: sandbox.root.path, paneID: "pane")
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: context)
    let notified = await waitUntil {
      self.recorder.notices.contains("Fixture: selectedcontents")
    }
    XCTAssertTrue(notified, "reads outside the plugin stay allowed")
    let dataFolder = sandbox.root.appendingPathComponent("PluginData/dev.test.proc")
    let temporaryFolder = sandbox.root.appendingPathComponent("tmp/dev.test.proc")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: dataFolder.appendingPathComponent("data-marker").path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: temporaryFolder.appendingPathComponent("tmp-marker").path))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: outside.path), "the child ran under the seatbelt")
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: pluginFolder.appendingPathComponent("folder-marker").path),
      "the plugin's own code folder is read-only")
    XCTAssertEqual(catalog.plugins.first?.strikes, 0)
    catalog.shutdownAll()
  }

  func testMissingSandboxLauncherFailsClosed() async throws {
    let marker = sandbox.root.appendingPathComponent("ran-unconfined")
    try install(script: "#!/bin/sh\ntouch \"\(marker.path)\"\n" + rpcResponderScript())
    let catalog = catalog(
      sandboxLauncherPath: sandbox.root.appendingPathComponent("no-sandbox-exec").path)
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: marker.path),
      "never falls back to running the plugin directly")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.strikes, 1)
    XCTAssertTrue(plugin.log.contains { $0.contains("never run unconfined") })
  }

  func testNonExecutableEntryIsIncompatible() throws {
    try install(script: rpcResponderScript(), executable: false)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    guard case .incompatible(let reason)? = catalog.plugins.first?.status else {
      return XCTFail("expected incompatible")
    }
    XCTAssertTrue(reason.contains("executable"))
  }

  /// A worker that dies on its own is the plugin's fault: a strike each time,
  /// and the third disables it — not a silent relaunch on every listing.
  func testAWorkerThatCrashesCostsAStrikeAndThreeDisableIt() async throws {
    try install(script: "#!/bin/sh\nexit 3\n")
    let catalog = catalog(initializeTimeout: 2)
    var notices: [String] = []
    catalog.onNotice = { notices.append($0) }
    for attempt in 1...PluginRecord.maxStrikes {
      await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
      XCTAssertEqual(catalog.plugins.first?.strikes, attempt)
    }
    XCTAssertEqual(catalog.plugins.first?.status, .autoDisabled)
    XCTAssertTrue(notices.contains { $0.contains("disabled after repeated errors") }, "\(notices)")
    XCTAssertTrue(
      catalog.plugins.first?.log.contains { $0.contains("exited with status 3") } ?? false,
      "\(catalog.plugins.first?.log ?? [])")
  }

  /// A worker that refuses the handshake is stopped, not left running beside
  /// the next one the following call would launch.
  func testAWorkerThatFailsTheHandshakeIsStopped() async throws {
    try install(
      script: #"""
        #!/bin/sh
        while :; do
          IFS= read -r header || exit 0
          len=$(printf '%s' "$header" | tr -d '\r' | sed -n 's/^Content-Length: *//p')
          [ -z "$len" ] && continue
          IFS= read -r blank
          body=$(dd bs=1 count="$len" 2>/dev/null)
          id=$(printf '%s' "$body" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')
          r="{\"id\":$id,\"error\":\"not today\"}"
          printf 'Content-Length: %d\r\n\r\n%s' "$(printf '%s' "$r" | wc -c | tr -d ' ')" "$r"
        done
        """#)
    let catalog = catalog()
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    let gone = await waitUntil {
      processes(matching: self.sandbox.pluginsDir.path + "/proc/plugin.sh").isEmpty
    }
    XCTAssertTrue(gone, "the refused worker was stopped")
    XCTAssertEqual(catalog.plugins.first?.strikes, 1)
    catalog.shutdownAll()
  }
}
