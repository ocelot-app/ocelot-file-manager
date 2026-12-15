import XCTest

/// A tier-A plugin serves one call at a time. A call waiting behind a slow
/// one must not be timed while it waits, or a healthy plugin is paused for
/// being clicked twice; a call waiting behind a hung one must not run.
@MainActor
final class PluginCallGateTests: XCTestCase {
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

  private let pluginID = "dev.test.slow"

  /// A command that keeps the plugin busy for `busyMs`, and a column `c` that answers at once.
  private func installSlowPlugin(busyMs: Int) throws -> PluginCatalog {
    let manifest = manifestJSON(
      id: pluginID,
      commands: #"[{"id":"t.run","title":"Run","availability":{"minSelection":0}}]"#
    )
    .replacingOccurrences(
      of: #""entry": "main.js""#,
      with: #""columns": [{"id": "c", "title": "C"}], "entry": "main.js""#)
    try sandbox.install(
      "slow", manifest: manifest,
      script: """
        ocelot.onCommand("t.run", function () {
          ocelot.log("info", "command started");
          var end = Date.now() + \(busyMs);
          while (Date.now() < end) {}
          ocelot.log("info", "command finished");
        });
        ocelot.provideColumn("c", function (paths) {
          ocelot.log("info", "column ran");
          var out = {}; paths.forEach(function (p) { out[p] = "v"; }); return out;
        });
        """)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    catalog.setEnabled(pluginID, true)
    return catalog
  }

  private var command: CommandID { qualified("t.run", plugin: pluginID) }

  func testTwoClicksOnASlowCommandBothRunAndCostNothing() async throws {
    let catalog = try installSlowPlugin(busyMs: 600)
    // Below the two runs together, well above one: only a call whose clock
    // ran while it waited would be late.
    PluginCatalog.commandTimeoutOverride = 1.0
    async let first: Void = catalog.execute(command, context: testContext)
    async let second: Void = catalog.execute(command, context: testContext)
    _ = await (first, second)
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.status, .ok, "\(plugin.log)")
    XCTAssertEqual(plugin.strikes, 0, "\(plugin.log)")
    XCTAssertEqual(recorder.logs.filter { $0.contains("command started") }.count, 2)
  }

  func testAColumnBehindASlowCommandGetsItsValues() async throws {
    let catalog = try installSlowPlugin(busyMs: 600)
    PluginCatalog.commandTimeoutOverride = 1.0
    PluginCatalog.columnTimeoutOverride = 0.4
    let running = Task { await catalog.execute(command, context: testContext) }
    let started = await waitUntil {
      self.recorder.logs.contains { $0.contains("command started") }
    }
    XCTAssertTrue(started)
    let column = try XCTUnwrap(catalog.activeColumns.first)
    let values = await catalog.columnValues(
      column, items: [PluginCatalog.ColumnItem(path: "/d/a", mtime: nil)],
      context: CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p"))
    await running.value
    XCTAssertEqual(values["/d/a"], .text("v"), "the column waited its turn")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.strikes, 0, "\(plugin.log)")
    XCTAssertEqual(plugin.status, .ok)
  }

  func testAHungCommandCostsOneStrikeAndTheCallBehindItNeverRuns() async throws {
    let catalog = try installSlowPlugin(busyMs: 1_500)
    PluginCatalog.commandTimeoutOverride = 0.3
    let start = ContinuousClock.now
    async let first: Void = catalog.execute(command, context: testContext)
    async let second: Void = catalog.execute(command, context: testContext)
    _ = await (first, second)
    XCTAssertLessThan(
      ContinuousClock.now - start, .milliseconds(1_200),
      "the waiting call gave up with the plugin, not after the hung script")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.status, .unresponsive)
    XCTAssertEqual(plugin.strikes, 1, "one hang, one strike: \(plugin.log)")
    // The hung script ends and frees the queue: the call that waited behind
    // it must not start then.
    let hungEnded = await waitUntil {
      self.recorder.logs.contains { $0.contains("command finished") }
    }
    XCTAssertTrue(hungEnded)
    XCTAssertEqual(recorder.logs.filter { $0.contains("command started") }.count, 1)
  }

  /// A column call cancelled while it waited (the pane left the folder) does
  /// not run when its turn comes.
  func testACancelledWaiterDoesNotRun() async throws {
    let catalog = try installSlowPlugin(busyMs: 600)
    PluginCatalog.commandTimeoutOverride = 2.0
    let running = Task { await catalog.execute(command, context: testContext) }
    let started = await waitUntil {
      self.recorder.logs.contains { $0.contains("command started") }
    }
    XCTAssertTrue(started)
    let column = try XCTUnwrap(catalog.activeColumns.first)
    let waiting = Task {
      await catalog.columnValues(
        column, items: [PluginCatalog.ColumnItem(path: "/d/a", mtime: nil)],
        context: CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p"))
    }
    waiting.cancel()
    let values = await waiting.value
    await running.value
    XCTAssertTrue(values.isEmpty, "\(values)")
    XCTAssertFalse(recorder.logs.contains { $0.contains("column ran") }, "\(recorder.logs)")
  }
}
