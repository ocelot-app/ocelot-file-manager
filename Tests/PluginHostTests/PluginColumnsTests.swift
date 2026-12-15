import XCTest

/// Fake runtime counting batched column calls.
final class CountingRuntime: PluginRuntime, @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`: plugin calls record while the test reads.
  private var recorded: [[String]] = []
  var delay: TimeInterval = 0
  var calls: [[String]] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }
  func execute(_ command: CommandID, context: CommandContext) async throws {}
  private func record(_ paths: [String]) {
    lock.lock()
    recorded.append(paths)
    lock.unlock()
  }
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  {
    record(paths)
    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
    return Dictionary(
      uniqueKeysWithValues: paths.map {
        ($0, ColumnValue.text("v:" + ($0 as NSString).lastPathComponent))
      })
  }
  func deactivate() async {}
}

/// Fake runtime answering with fixed values.
final class FixedRuntime: PluginRuntime, @unchecked Sendable {
  let values: [String: ColumnValue]
  init(values: [String: ColumnValue]) { self.values = values }
  func execute(_ command: CommandID, context: CommandContext) async throws {}
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  { values }
  func deactivate() async {}
}

@MainActor
final class PluginColumnsTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private let columnManifest = manifestJSON(
    id: "dev.test.col", permissions: [],
    commands: "[]"
  ).replacingOccurrences(
    of: #""commands": []"#,
    with:
      #""commands": [], "columns": [{"id": "c.one", "title": "One", "width": 40, "badge": true}]"#)

  func testColumnCacheEvictionAndInvalidation() async {
    let cache = ColumnCache(capacity: 3)
    let col = ColumnID("c")
    await cache.store([
      (ColumnCache.key(path: "/a/1", mtime: nil, column: col), "/a/1", "/a", col, .text("1")),
      (ColumnCache.key(path: "/a/2", mtime: nil, column: col), "/a/2", "/a", col, .text("2")),
      (ColumnCache.key(path: "/b/3", mtime: nil, column: col), "/b/3", "/b", col, .text("3")),
    ])
    // touch → /a/2 is LRU
    _ = await cache.lookup([ColumnCache.key(path: "/a/1", mtime: nil, column: col)])
    await cache.store([
      (ColumnCache.key(path: "/b/4", mtime: nil, column: col), "/b/4", "/b", col, .text("4"))
    ])
    var count = await cache.count
    XCTAssertEqual(count, 3, "capacity is a hard cap")
    var hits = await cache.lookup([ColumnCache.key(path: "/a/2", mtime: nil, column: col)])
    XCTAssertTrue(hits.isEmpty, "LRU victim evicted")

    await cache.invalidate(directory: "/b")
    count = await cache.count
    XCTAssertEqual(count, 1, "only /b entries dropped")
    hits = await cache.lookup([ColumnCache.key(path: "/a/1", mtime: nil, column: col)])
    XCTAssertEqual(hits.count, 1)
    await cache.invalidate(column: col)
    count = await cache.count
    XCTAssertEqual(count, 0)
    XCTAssertNotEqual(
      ColumnCache.key(path: "/x", mtime: Date(timeIntervalSince1970: 1), column: col),
      ColumnCache.key(path: "/x", mtime: Date(timeIntervalSince1970: 2), column: col),
      "mtime is part of the key")
  }

  func testOneBatchPerLoadThenCacheHitsAndOversizedBatchTruncates() async throws {
    try sandbox.install("col", manifest: columnManifest, script: "")
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    let fake = CountingRuntime()
    catalog.runtimeFactory = { _, _, _ in fake }
    catalog.scan()
    catalog.setEnabled("dev.test.col", true)
    let column = try XCTUnwrap(catalog.activeColumns.first)
    XCTAssertTrue(column.declared.isBadge)

    let items = (0..<50).map {
      PluginCatalog.ColumnItem(path: "/dir/f\($0)", mtime: Date(timeIntervalSince1970: 1))
    }
    let ctx = CommandContext(selectionPaths: [], directoryPath: "/dir", paneID: "p")
    let first = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(first.count, 50)
    XCTAssertEqual(first["/dir/f7"], .text("v:f7"))
    XCTAssertEqual(fake.calls.count, 1, "exactly one batched call per load")
    XCTAssertEqual(fake.calls[0].count, 50)

    let second = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(second.count, 50)
    XCTAssertEqual(fake.calls.count, 1, "all served from the cache")

    var touched = items
    touched[3] = PluginCatalog.ColumnItem(path: "/dir/f3", mtime: Date(timeIntervalSince1970: 2))
    _ = await catalog.columnValues(column, items: touched, context: ctx)
    XCTAssertEqual(fake.calls.count, 2)
    XCTAssertEqual(
      fake.calls[1], ["/dir/f3"], "only the touched file is refetched (mtime in the key)")

    await catalog.invalidateColumns(directory: "/dir")
    _ = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(fake.calls.count, 3, "a watcher event for the directory refetches it")

    let big = (0..<2_001).map { PluginCatalog.ColumnItem(path: "/big/f\($0)", mtime: nil) }
    let bigResult = await catalog.columnValues(
      column, items: big,
      context: CommandContext(selectionPaths: [], directoryPath: "/big", paneID: "p"))
    XCTAssertEqual(fake.calls.last?.count, 2_000, "batch capped")
    XCTAssertEqual(
      bigResult["/big/f2000"], .text("…"), "beyond the cap the column shows an ellipsis")

    catalog.setEnabled("dev.test.col", false)
    XCTAssertTrue(catalog.activeColumns.isEmpty)
    let dropped = await waitUntilAsync { await catalog.columnCache.count == 0 }
    XCTAssertTrue(dropped, "disabling drops cached values")
  }

  func testColumnBudgetTimeoutMarksUnresponsive() async throws {
    try sandbox.install("col", manifest: columnManifest, script: "")
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    let fake = CountingRuntime()
    fake.delay = 1.0
    catalog.runtimeFactory = { _, _, _ in fake }
    catalog.scan()
    catalog.setEnabled("dev.test.col", true)
    let column = try XCTUnwrap(catalog.activeColumns.first)
    PluginCatalog.columnTimeoutOverride = 0.2
    defer { PluginCatalog.columnTimeoutOverride = nil }
    let t0 = Date()
    let values = await catalog.columnValues(
      column, items: [PluginCatalog.ColumnItem(path: "/d/x", mtime: nil)],
      context: CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p"))
    XCTAssertLessThan(Date().timeIntervalSince(t0), 0.8)
    XCTAssertTrue(values.isEmpty, "over budget → cells stay empty")
    XCTAssertEqual(catalog.plugins.first?.status, .unresponsive)
  }

  func testATypedColumnRefusesValuesOfAnotherTypeAndLogsIt() async throws {
    let manifest = columnManifest.replacingOccurrences(
      of: #""badge": true}"#, with: #""type": "number"}"#)
    try sandbox.install("typed", manifest: manifest, script: "")
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.runtimeFactory = { _, _, _ in
      FixedRuntime(values: ["/d/a": .text("12"), "/d/b": .text("abc"), "/d/c": .empty])
    }
    catalog.scan()
    catalog.setEnabled("dev.test.col", true)
    let column = try XCTUnwrap(catalog.activeColumns.first)
    XCTAssertEqual(column.declared.type, .number)
    let items = ["/d/a", "/d/b", "/d/c"].map { PluginCatalog.ColumnItem(path: $0, mtime: nil) }
    let values = await catalog.columnValues(
      column, items: items,
      context: CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p"))
    XCTAssertEqual(values["/d/a"], .number(12))
    XCTAssertEqual(values["/d/b"], .empty, "a string in a number column is an empty cell")
    XCTAssertEqual(values["/d/c"], .empty)
    XCTAssertTrue(
      catalog.plugins.first?.log.contains { $0.contains("not of type number") } ?? false,
      "and the plugin's log says why")
  }

  func testJSColumnProviderRoundTrip() async throws {
    let folder = try sandbox.install(
      "js", manifest: columnManifest,
      script: """
        ocelot.provideColumn("c.one", function (paths, ctx) {
          var out = {};
          paths.forEach(function (p, i) {
            if (i === 0) out[p] = "text";
            else if (i === 1) out[p] = { symbol: "pencil", color: "orange" };
            else if (i === 2) out[p] = null;
            else out[p] = ctx.directoryPath;
          });
          out["/not/asked"] = "ignored";
          return out;
        });
        """)
    let manifest = try PluginManifest.decode(Data(columnManifest.utf8))
    let rt = JSPluginRuntime(
      manifest: manifest, folderURL: folder, services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let values = try await rt.columnValues(
      ColumnID("c.one"), paths: ["/a", "/b", "/c", "/d"],
      context: CommandContext(selectionPaths: [], directoryPath: "/dir", paneID: "p"))
    XCTAssertEqual(values["/a"], .text("text"))
    XCTAssertEqual(values["/b"], .badge(symbol: "pencil", colorName: "orange"))
    XCTAssertEqual(values["/c"], .empty)
    XCTAssertEqual(values["/d"], .text("/dir"))
    XCTAssertNil(values["/not/asked"], "only the requested paths are read")
    XCTAssertEqual(ColumnValue.badge(symbol: "pencil", colorName: "orange").sortText, "pencil")
    XCTAssertTrue(ColumnValue.empty.isEmpty)
  }

  func testAnOverDeepColumnValueIsAnEmptyCellNotACrash() async throws {
    let folder = try sandbox.install(
      "deep", manifest: columnManifest,
      script: """
        ocelot.provideColumn("c.one", function (paths, ctx) {
          var root = {}, node = root;
          for (var i = 0; i < 5000; i++) { node.a = {}; node = node.a; }
          var out = {}; out[paths[0]] = root;
          return out;
        });
        """)
    let manifest = try PluginManifest.decode(Data(columnManifest.utf8))
    let rt = JSPluginRuntime(
      manifest: manifest, folderURL: folder, services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let values = try await rt.columnValues(
      ColumnID("c.one"), paths: ["/a"],
      context: CommandContext(selectionPaths: [], directoryPath: "/dir", paneID: "p"))
    XCTAssertEqual(
      values["/a"], .empty, "the shape is read one level deep; the nesting below is never copied")
  }

  func testAPluginInvalidationDropsOnlyItsNamedPathsAndTellsThePanes() async throws {
    // selection.read: the command reads the selected paths to name what changed.
    let manifest = manifestJSON(
      id: "dev.test.col", permissions: ["selection.read"],
      commands: #"[{"id":"t.run","title":"Run","availability":{"minSelection":0}}]"#
    )
    .replacingOccurrences(
      of: #""entry": "main.js""#,
      with: #""columns": [{"id": "c", "title": "C"}], "entry": "main.js""#)
    try sandbox.install(
      "col", manifest: manifest,
      script: """
        var calls = 0;
        ocelot.provideColumn("c", function (paths) {
          calls += 1;
          var out = {}; paths.forEach(function (p) { out[p] = "v" + calls; }); return out;
        });
        ocelot.onCommand("t.run", function (ctx) {
          if (ctx.selectionPaths.length) ocelot.invalidateColumn("c", ctx.selectionPaths); else ocelot.invalidateColumn("c");
        });
        """)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    catalog.setEnabled("dev.test.col", true)
    var changed = 0
    catalog.onColumnValuesChanged = { changed += 1 }
    let column = try XCTUnwrap(catalog.activeColumns.first)
    let items = [
      PluginCatalog.ColumnItem(path: "/d/a", mtime: nil),
      PluginCatalog.ColumnItem(path: "/d/b", mtime: nil),
    ]
    let ctx = CommandContext(selectionPaths: [], directoryPath: "/d", paneID: "p")
    let first = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(first["/d/a"], .text("v1"))
    await catalog.execute(
      qualified("t.run", plugin: "dev.test.col"),
      context: CommandContext(selectionPaths: ["/d/a"], directoryPath: "/d", paneID: "p"))
    let told = await waitUntil { changed == 1 }
    XCTAssertTrue(told, "panes re-ask after an invalidation")
    let second = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(second["/d/a"], .text("v2"), "the named path was fetched again")
    XCTAssertEqual(second["/d/b"], .text("v1"), "the other path stayed cached")
    await catalog.execute(qualified("t.run", plugin: "dev.test.col"), context: ctx)
    _ = await waitUntil { changed == 2 }
    let third = await catalog.columnValues(column, items: items, context: ctx)
    XCTAssertEqual(third["/d/b"], .text("v3"), "without paths the whole column is dropped")
  }

  func testInvalidationsAreRateLimitedPerPlugin() async throws {
    let manifest = manifestJSON(
      id: "dev.test.col", permissions: [],
      commands: #"[{"id":"t.run","title":"Run","availability":{"minSelection":0}}]"#
    )
    .replacingOccurrences(
      of: #""entry": "main.js""#,
      with: #""columns": [{"id": "c", "title": "C"}], "entry": "main.js""#)
    try sandbox.install(
      "col", manifest: manifest,
      script: """
        ocelot.provideColumn("c", function (paths) { return {}; });
        ocelot.onCommand("t.run", function () { for (var i = 0; i < 30; i++) ocelot.invalidateColumn("c"); });
        """)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    catalog.setEnabled("dev.test.col", true)
    var changed = 0
    catalog.onColumnValuesChanged = { changed += 1 }
    await catalog.execute(qualified("t.run", plugin: "dev.test.col"), context: testContext)
    let plugin = try XCTUnwrap(catalog.plugins.first)
    let dropped = await waitUntil {
      plugin.log.contains { $0.contains("invalidateColumn dropped") }
    }
    XCTAssertTrue(dropped, "\(plugin.log)")
    XCTAssertLessThanOrEqual(
      changed, PluginOutputLimiter.invalidationsPerSecond, "a loop is cut at the rate limit")
    XCTAssertEqual(plugin.strikes, 0, "throttling is not a strike")
  }

  func testTheCacheDropsOneColumnsNamedPathsOnly() async {
    let cache = ColumnCache(capacity: 10)
    let mine = ColumnID("p/c")
    let theirs = ColumnID("q/c")
    await cache.store([
      (ColumnCache.key(path: "/a", mtime: nil, column: mine), "/a", "/", mine, .text("1")),
      (ColumnCache.key(path: "/b", mtime: nil, column: mine), "/b", "/", mine, .text("2")),
      (ColumnCache.key(path: "/a", mtime: nil, column: theirs), "/a", "/", theirs, .text("3")),
    ])
    await cache.invalidate(column: mine, paths: ["/a", "/absent"])
    let left = await cache.lookup([
      ColumnCache.key(path: "/a", mtime: nil, column: mine),
      ColumnCache.key(path: "/b", mtime: nil, column: mine),
      ColumnCache.key(path: "/a", mtime: nil, column: theirs),
    ])
    XCTAssertEqual(left.count, 2)
    XCTAssertNil(left[ColumnCache.key(path: "/a", mtime: nil, column: mine)])
    XCTAssertEqual(
      left[ColumnCache.key(path: "/a", mtime: nil, column: theirs)], .text("3"),
      "another plugin's value is untouched")
    let count = await cache.count
    XCTAssertEqual(count, 2)
  }

  /// A plugin's invalidation of a few paths drops exactly those paths, every
  /// mtime of each, and nothing whose path merely starts the same way.
  func testInvalidatingPathsIsExactEvenWithBarsInNames() async {
    let cache = ColumnCache(capacity: 10)
    let column = ColumnID("p/c")
    let old = Date(timeIntervalSince1970: 1)
    await cache.store([
      (ColumnCache.key(path: "/a", mtime: nil, column: column), "/a", "/", column, .text("1")),
      (ColumnCache.key(path: "/a", mtime: old, column: column), "/a", "/", column, .text("2")),
      (ColumnCache.key(path: "/a|b", mtime: nil, column: column), "/a|b", "/", column, .text("3")),
    ])
    await cache.invalidate(column: column, paths: ["/a"])
    let left = await cache.lookup([
      ColumnCache.key(path: "/a", mtime: nil, column: column),
      ColumnCache.key(path: "/a", mtime: old, column: column),
      ColumnCache.key(path: "/a|b", mtime: nil, column: column),
    ])
    XCTAssertEqual(Array(left.values), [.text("3")])
  }
}
