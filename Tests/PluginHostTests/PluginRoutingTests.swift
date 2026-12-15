import XCTest

/// Contributions are known by their owner (`plugin:<plugin>/<id>`): two
/// plugins may declare the same command or column id, and every call, menu
/// item and cached value still belongs to exactly one of them.
@MainActor
final class PluginRoutingTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private let columnCommands = #"[{"id":"t.run","title":"Run","availability":{"minSelection":0}}]"#

  private func manifest(_ id: String) -> String {
    manifestJSON(id: id, commands: columnCommands)
      .replacingOccurrences(
        of: #""entry": "main.js""#,
        with: #""columns": [{"id": "c", "title": "C"}], "entry": "main.js""#)
  }

  private let calls = OwnerRuntime.Calls()

  private func twoPlugins() throws -> PluginCatalog {
    try sandbox.install("a", manifest: manifest("dev.test.a"), script: "")
    try sandbox.install("b", manifest: manifest("dev.test.b"), script: "")
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    let calls = self.calls
    catalog.runtimeFactory = { manifest, _, _ in OwnerRuntime(pluginID: manifest.id, calls: calls) }
    catalog.scan()
    catalog.setEnabled("dev.test.a", true)
    catalog.setEnabled("dev.test.b", true)
    return catalog
  }

  func testTheSameCommandIDInTwoPluginsReachesEachOwner() async throws {
    let catalog = try twoPlugins()
    let ids = catalog.activeCommands.map(\.qualifiedID.rawValue)
    XCTAssertEqual(
      ids, ["plugin:dev.test.a/t.run", "plugin:dev.test.b/t.run"],
      "both registered, in folder order")
    XCTAssertEqual(
      catalog.activeCommands.map(\.descriptor.id.rawValue), ids, "menus render the qualified ids")
    XCTAssertEqual(
      catalog.activeCommands.map(\.declared.id.rawValue), ["t.run", "t.run"],
      "each plugin keeps its own id")
    await catalog.execute(qualified("t.run", plugin: "dev.test.b"), context: testContext)
    XCTAssertEqual(calls.snapshot, ["dev.test.b:t.run"], "the second plugin, not the first match")
    await catalog.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(calls.snapshot, ["dev.test.b:t.run"], "a bare id names nobody")
  }

  func testTheSameColumnIDInTwoPluginsKeepsSeparateValuesAndCaches() async throws {
    let catalog = try twoPlugins()
    let columns = catalog.activeColumns
    XCTAssertEqual(columns.map(\.qualifiedID.rawValue), ["dev.test.a/c", "dev.test.b/c"])
    XCTAssertEqual(
      columns.map(\.spec.id.rawValue), ["dev.test.a/c", "dev.test.b/c"],
      "the list shows qualified ids")
    let items = [PluginCatalog.ColumnItem(path: "/d/x", mtime: nil)]
    let context = CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p")
    let fromA = await catalog.columnValues(columns[0], items: items, context: context)
    let fromB = await catalog.columnValues(columns[1], items: items, context: context)
    XCTAssertEqual(fromA["/d/x"], .text("dev.test.a"))
    XCTAssertEqual(fromB["/d/x"], .text("dev.test.b"))
    let cachedB = await catalog.columnValues(columns[1], items: items, context: context)
    XCTAssertEqual(
      cachedB["/d/x"], .text("dev.test.b"),
      "a cache hit is the owner's value, never the other plugin's")
    XCTAssertEqual(
      calls.snapshot.filter { $0.hasSuffix(":c") }.count, 2,
      "one call per owner; the third was a cache hit")
    catalog.setEnabled("dev.test.a", false)
    let droppedA = await waitUntilAsync { await catalog.columnCache.count == 1 }
    XCTAssertTrue(droppedA, "disabling one plugin drops only its own cache")
    let stillB = await catalog.columnValues(columns[1], items: items, context: context)
    XCTAssertEqual(stillB["/d/x"], .text("dev.test.b"))
  }
}

/// Answers every call with its own plugin id and records who was called.
private final class OwnerRuntime: PluginRuntime, @unchecked Sendable {
  final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []
    func record(_ call: String) {
      lock.lock()
      calls.append(call)
      lock.unlock()
    }
    var snapshot: [String] {
      lock.lock()
      defer { lock.unlock() }
      return calls
    }
  }
  let pluginID: String
  let calls: Calls
  init(pluginID: String, calls: Calls) {
    self.pluginID = pluginID
    self.calls = calls
  }
  func execute(_ command: CommandID, context: CommandContext) async throws {
    calls.record("\(pluginID):\(command.rawValue)")
  }
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  {
    calls.record("\(pluginID):\(column.rawValue)")
    return Dictionary(uniqueKeysWithValues: paths.map { ($0, ColumnValue.text(pluginID)) })
  }
  func deactivate() async {}
}
