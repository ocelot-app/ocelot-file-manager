import XCTest

/// Hostile and unlucky plugins: a worker that must die with "Disable", two
/// callers racing a cold start, one hang that must cost one strike, inputs at
/// the size limits, and a cwd outside the context.
@MainActor
final class PluginHostEdgeCaseTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() {
    PluginCatalog.commandTimeoutOverride = nil
    PluginCatalog.columnTimeoutOverride = nil
    sandbox.tearDown()
  }

  /// POSIX sh JSON-RPC responder; `executeDelay` makes `execute` sleep first.
  /// `dd bs=1` reads exactly the body: `head -c` over-reads a pipe when the next
  /// frame is already queued and would swallow it.
  private func responder(executeDelay: Int = 0) -> String {
    """
    #!/bin/sh
    echo "started" 1>&2
    while :; do
      IFS= read -r header || exit 0
      len=$(printf '%s' "$header" | tr -d '\\r' | sed -n 's/^Content-Length: *//p')
      [ -z "$len" ] && continue
      IFS= read -r blank
      body=$(dd bs=1 count="$len" 2>/dev/null)
      id=$(printf '%s' "$body" | sed -n 's/.*"id":\\([0-9][0-9]*\\).*/\\1/p')
      method=$(printf '%s' "$body" | sed -n 's/.*"method":"\\([a-zA-Z]*\\)".*/\\1/p')
      echo "got id=$id method=$method" 1>&2
      case "$method" in
        execute) sleep \(executeDelay) ;;
        shutdown) exit 0 ;;
      esac
      r="{\\"id\\":$id,\\"result\\":{\\"ok\\":true}}"
      printf 'Content-Length: %d\\r\\n\\r\\n%s' "$(printf '%s' "$r" | wc -c | tr -d ' ')" "$r"
    done
    """
  }

  private let processManifest = manifestJSON(
    id: "dev.test.proc", runtime: "process",
    commands: #"[{"id":"t.run","title":"Run"}]"#
  )
  .replacingOccurrences(
    of: #""entry": "main.js""#,
    with: #""entry": "plugin.sh", "columns": [{"id": "c.one", "title": "One"}]"#)

  private func installProcessPlugin(_ script: String) throws {
    let dir = try sandbox.install("proc", manifest: processManifest, script: "")
    let entry = dir.appendingPathComponent("plugin.sh")
    try script.write(to: entry, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
  }

  private func processCatalog() -> PluginCatalog {
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.temporaryRoot = sandbox.temporaryRoot
    catalog.scan()
    catalog.setEnabled("dev.test.proc", true)
    return catalog
  }

  /// pids of plugin.sh processes living in this sandbox (the path is unique per test).
  private func workerPIDs() -> [String] {
    processes(matching: sandbox.pluginsDir.path + "/proc/plugin.sh")
  }

  func testDisablingAPluginStopsItsWorkerProcess() async throws {
    try installProcessPlugin(responder())
    let catalog = processCatalog()
    await catalog.execute(qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    XCTAssertEqual(workerPIDs().count, 1, "the worker runs after the first call")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: sandbox.temporaryRoot.appendingPathComponent("dev.test.proc").path),
      "the worker's temporary folder is the catalog's, inside the sandbox")

    catalog.setEnabled("dev.test.proc", false)
    let stopped = await waitUntil { self.workerPIDs().isEmpty }
    XCTAssertTrue(stopped, "Disable must terminate the child, not orphan it")
  }

  func testConcurrentColdStartLaunchesOneWorker() async throws {
    try installProcessPlugin(responder())
    let catalog = processCatalog()
    let column = try XCTUnwrap(catalog.activeColumns.first)
    let context = CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p")
    async let first = catalog.columnValues(
      column, items: [.init(path: "/d/a", mtime: nil)], context: context)
    async let second = catalog.columnValues(
      column, items: [.init(path: "/d/b", mtime: nil)], context: context)
    _ = await (first, second)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(
      recorder.logs.filter { $0.contains("started") }.count, 1, "two callers share one launch")
    XCTAssertEqual(
      catalog.plugins.first?.strikes, 0, "\(catalog.plugins.first?.log ?? []) host=\(recorder.logs)"
    )
    catalog.shutdownAll()
  }

  func testOneHungRequestCostsOneStrikeNotOnePerCaller() async throws {
    try installProcessPlugin(responder(executeDelay: 5))
    PluginCatalog.commandTimeoutOverride = 1.0
    let catalog = processCatalog()
    async let first: Void = catalog.execute(
      qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    async let second: Void = catalog.execute(
      qualified("t.run", plugin: "dev.test.proc"), context: testContext)
    _ = await (first, second)
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(
      plugin.strikes, 1,
      "the call that hit its deadline strikes; the one that lost its transport does not: \(plugin.log)"
    )
    XCTAssertTrue(plugin.log.contains { $0.contains("was dropped") })
    XCTAssertEqual(plugin.status, .ok)
  }

  func testReadTextRefusesALargeFileWithoutReadingIt() async throws {
    let big = sandbox.root.appendingPathComponent("big.bin")
    try Data(count: 2 * 1_024 * 1_024).write(to: big)
    let folder = try sandbox.install(
      "p", manifest: manifestJSON(permissions: ["file.readText"]),
      script: """
        ocelot.onCommand("t.run", function (ctx) { ocelot.readText(ctx.selectionPaths[0]); });
        """)
    let manifest = try PluginManifest.decode(
      Data(manifestJSON(permissions: ["file.readText"]).utf8))
    let runtime = JSPluginRuntime(
      manifest: manifest, folderURL: folder, services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let context = CommandContext(
      selectionPaths: [big.path], directoryPath: sandbox.root.path, paneID: "p")
    do {
      try await runtime.execute(CommandID("t.run"), context: context)
      XCTFail("2 MB exceeds the 1 MB cap")
    } catch PluginError.scriptError(let message) {
      XCTAssertTrue(message.contains("larger"), message)
    }
  }

  func testSpawnRefusesACwdOutsideTheContext() async throws {
    let folder = try sandbox.install(
      "p", manifest: manifestJSON(permissions: ["process.spawn:pwd"]),
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var ok = ocelot.spawn("pwd", [], ctx.directoryPath);
          ocelot.log("info", "ok status=" + ok.status);
          var bad = ocelot.spawn("pwd", [], "/");
          ocelot.log("info", "bad error=" + bad.error);
        });
        """)
    let manifest = try PluginManifest.decode(
      Data(manifestJSON(permissions: ["process.spawn:pwd"]).utf8))
    let runtime = JSPluginRuntime(
      manifest: manifest, folderURL: folder, services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let context = CommandContext(selectionPaths: [], directoryPath: sandbox.root.path, paneID: "p")
    do {
      try await runtime.execute(CommandID("t.run"), context: context)
    } catch {
      // The second spawn throws into JS; the logs tell what happened before.
    }
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("ok status=0") }, "the context folder is allowed")
    XCTAssertFalse(recorder.logs.contains { $0.contains("bad error=undefined") }, "'/' is refused")
  }

  func testOversizedManifestIsSkippedWithALogLine() throws {
    let padding = String(repeating: "x", count: PluginCatalog.maxManifestBytes + 10)
    try sandbox.install(
      "huge", manifest: #"{ "id": "dev.test.huge", "name": "\#(padding)" }"#, script: "")
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    XCTAssertTrue(catalog.plugins.isEmpty)
    XCTAssertTrue(recorder.logs.contains { $0.contains("larger") })
  }

  func testColumnProviderReturningANonObjectIsAScriptError() async throws {
    let manifest = manifestJSON(id: "dev.test.col", commands: "[]")
      .replacingOccurrences(
        of: #""commands": []"#,
        with: #""commands": [], "columns": [{"id": "c.one", "title": "One"}]"#)
    let folder = try sandbox.install(
      "col", manifest: manifest,
      script: """
        ocelot.provideColumn("c.one", function (paths, ctx) { return "not an object"; });
        """)
    let runtime = JSPluginRuntime(
      manifest: try PluginManifest.decode(Data(manifest.utf8)), folderURL: folder,
      services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    do {
      _ = try await runtime.columnValues(ColumnID("c.one"), paths: ["/a"], context: testContext)
      XCTFail("a string is not {path: value}")
    } catch PluginError.scriptError(let message) {
      XCTAssertTrue(message.contains("object"))
    }
  }

  func testAManifestThatIsNotARegularFileIsSkippedAndTheScanEnds() throws {
    let folder = sandbox.pluginsDir.appendingPathComponent("fifo", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard mkfifo(folder.appendingPathComponent("manifest.json").path, 0o600) == 0 else {
      throw XCTSkip("cannot create a FIFO here")
    }
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()  // would block forever on a FIFO read
    XCTAssertTrue(catalog.plugins.isEmpty)
    XCTAssertNotNil(recorder.logs.first { $0.contains("not a regular file") }, "\(recorder.logs)")
  }
}
