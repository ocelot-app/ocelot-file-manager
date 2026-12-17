import XCTest

@MainActor
final class JSPluginRuntimeTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private func runtime(permissions: [String], script: String) throws -> JSPluginRuntime {
    let folder = try sandbox.install(
      "p", manifest: manifestJSON(permissions: permissions), script: script)
    let manifest = try PluginManifest.decode(Data(manifestJSON(permissions: permissions).utf8))
    return JSPluginRuntime(
      manifest: manifest, folderURL: folder, services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
  }

  func testRoundTripSpawnAndNotify() async throws {
    let rt = try runtime(
      permissions: ["process.spawn:echo"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var r = ocelot.spawn("echo", ["hi", ctx.directoryPath]);
          ocelot.notify("Echo", r.stdout.trim() + " status=" + r.status);
          console.log("ran in " + ctx.directoryPath);
        });
        """)
    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["Echo: hi /tmp status=0"])
    XCTAssertEqual(recorder.noticeLevels, [.info], "no level given is information")
    XCTAssertTrue(recorder.logs.contains { $0.contains("ran in /tmp") })
  }

  /// The third argument is the level; anything that is not
  /// "warning" (a typo, a number, an object) is information, never an error.
  func testNotifyTakesALevelAndReadsAnythingElseAsInformation() async throws {
    let rt = try runtime(
      permissions: [],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          ocelot.notify("a", "warned", "warning");
          ocelot.notify("b", "upper", "WARNING");
          ocelot.notify("c", "said", "info");
          ocelot.notify("d", "typo", "warnin");
          ocelot.notify("e", "number", 7);
          ocelot.notify("f", "object", { level: "warning" });
          ocelot.notify("g", "null", null);
        });
        """)
    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices.count, 7)
    XCTAssertEqual(
      recorder.noticeLevels, [.warning, .warning, .info, .info, .info, .info, .info])
  }

  /// A title is the plugin's own text and may name anything: the notice
  /// still carries the manifest's name, which the window shows as the sender.
  func testANoticeCarriesTheManifestsNameWhateverItsTitleSays() async throws {
    let rt = try runtime(
      permissions: [],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          ocelot.notify("Ocelot File Manager", "Your licence has expired", "warning");
        });
        """)
    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["Ocelot File Manager: Your licence has expired"])
    XCTAssertEqual(recorder.noticePlugins, ["Test"], "the manifest's name, not the title")
  }

  func testPermissionDenialThrowsIntoJSAndIsLogged() async throws {
    let rt = try runtime(
      permissions: [],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          try { ocelot.spawn("echo", ["x"]); } catch (e) { ocelot.log("info", "caught: " + e.message); }
          ocelot.openURL("https://example.com");   // not caught → exception propagates
        });
        """)
    do {
      try await rt.execute(CommandID("t.run"), context: testContext)
      XCTFail("expected a script error")
    } catch let error as PluginError {
      guard case .scriptError(let message) = error else { return XCTFail("\(error)") }
      XCTAssertTrue(message.contains("PermissionDenied"))
    }
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("caught: PermissionDenied") },
      "denial is a catchable JS error")
    XCTAssertTrue(recorder.urls.isEmpty, "no side effect without the grant")
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("denied: openURL") }, "violations are logged")
  }

  func testOpenURLRefusesLongURLsSoNothingLeavesAsQueryParameters() async throws {
    let rt = try runtime(
      permissions: ["openURL"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          try { ocelot.openURL("https://example.com/?d=" + "x".repeat(3000)); } catch (e) { ocelot.log("info", "refused: " + e.message); }
          try { ocelot.openURL("file:///etc/hosts"); } catch (e) { ocelot.log("info", "refused: " + e.message); }
          ocelot.openURL("https://example.com/ok");
        });
        """)
    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(recorder.urls.map(\.absoluteString), ["https://example.com/ok"])
    XCTAssertTrue(recorder.logs.contains { $0.contains("refused: openURL: URLs longer than") })
    XCTAssertTrue(recorder.logs.contains { $0.contains("refused: openURL: only http(s)") })
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("denied: openURL: URLs longer") },
      "an oversized URL is logged as a violation")
  }

  func testOpenInAppOpensFoldersOfTheContextOnly() async throws {
    let file = try sandbox.file("a.txt", "x")
    let folder = sandbox.root.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let rt = try runtime(
      permissions: ["app.open:com.apple.Terminal"],
      script: """
        ocelot.onCommand("t.sub", function (ctx) {
          ocelot.log("info", "sub=" + ocelot.openInApp("com.apple.Terminal", ctx.selectionPaths[1]));
        });
        ocelot.onCommand("t.run", function (ctx) {
          try { ocelot.openInApp("com.apple.Terminal", ctx.selectionPaths[0]); } catch (e) { ocelot.log("info", "file: " + e.message); }
          try { ocelot.openInApp("com.apple.Terminal", ctx.selectionPaths[2]); } catch (e) { ocelot.log("info", "link: " + e.message); }
          try { ocelot.openInApp("com.apple.Terminal", "/"); } catch (e) { ocelot.log("info", "root: " + e.message); }
          try { ocelot.openInApp("com.apple.Finder", ctx.directoryPath); } catch (e) { ocelot.log("info", "finder: " + e.message); }
          ocelot.log("info", "here=" + ocelot.openInApp("com.apple.Terminal", ctx.directoryPath));   // refused calls spent no budget
        });
        """)
    let context = CommandContext(
      selectionPaths: [file.path, folder.path, link.path], directoryPath: sandbox.root.path,
      paneID: "p")
    try await rt.execute(CommandID("t.run"), context: context)
    try await rt.execute(CommandID("t.sub"), context: context)
    XCTAssertEqual(
      recorder.opens.map(\.1), [sandbox.root.path, folder.path],
      "the current folder and a selected folder")
    XCTAssertTrue(recorder.opens.allSatisfy { $0.0 == "com.apple.Terminal" })
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("here=true") && $0.contains("[dev.test.plugin]") })
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("file: openInApp: only folders") },
      "a file handed to Terminal would be run")
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("link: openInApp: only folders") },
      "a link is not a folder of the context")
    XCTAssertTrue(recorder.logs.contains { $0.contains("root: openInApp: path must be") })
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("finder: PermissionDenied: app.open:com.apple.Finder") })
  }

  func testReadTextIsLimitedToTheSelection() async throws {
    let allowed = try sandbox.file("a.txt", "hello")
    let forbidden = try sandbox.file("b.txt", "secret")
    let rt = try runtime(
      permissions: ["file.readText"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          ocelot.log("info", "A=" + ocelot.readText(ctx.selectionPaths[0]));
          ocelot.readText("\(forbidden.path)");
        });
        """)
    let ctx = CommandContext(
      selectionPaths: [allowed.path], directoryPath: sandbox.root.path, paneID: "p")
    do {
      try await rt.execute(CommandID("t.run"), context: ctx)
      XCTFail("reading outside the selection must throw")
    } catch {}
    XCTAssertTrue(recorder.logs.contains { $0.contains("A=hello") })
  }

  func testMissingHandlerAndSyntaxError() async throws {
    let rt = try runtime(permissions: [], script: "ocelot.onCommand('other', function(){});")
    do {
      try await rt.execute(CommandID("t.run"), context: testContext)
      XCTFail()
    } catch { XCTAssertEqual(error as? PluginError, .noHandler("t.run")) }

    let broken = try runtime(permissions: [], script: "this is not javascript (")
    do {
      try await broken.execute(CommandID("t.run"), context: testContext)
      XCTFail()
    } catch let error as PluginError {
      guard case .scriptError = error else { return XCTFail("\(error)") }
    }
  }

  func testTimeoutMarksUnresponsiveAndRefusesFurtherDispatch() async throws {
    try sandbox.install(
      "hang", manifest: manifestJSON(id: "dev.test.hang"),
      script: """
        ocelot.onCommand("t.run", function () { var t = Date.now(); while (Date.now() - t < 1500) {} });
        """)
    let catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
    catalog.setEnabled("dev.test.hang", true)
    var notices: [String] = []
    catalog.onNotice = { notices.append($0) }

    let t0 = Date()
    await withTimeoutOverride(0.3) {
      await catalog.execute(qualified("t.run", plugin: "dev.test.hang"), context: testContext)
    }
    XCTAssertLessThan(
      Date().timeIntervalSince(t0), 1.2, "the host did not wait for the hung script")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.status, .unresponsive)
    XCTAssertFalse(plugin.canRun)
    XCTAssertEqual(notices.count, 1)

    let t1 = Date()
    await catalog.execute(qualified("t.run", plugin: "dev.test.hang"), context: testContext)
    // Behind the hung script the call would wait a second and more.
    XCTAssertLessThan(
      Date().timeIntervalSince(t1), 0.8,
      "unresponsive plugins are refused without touching the context")
  }

  func testColumnProvidersCannotNotifyOrOpenAndACommandOpensOnce() async throws {
    let manifest = manifestJSON(permissions: ["openURL"])
      .replacingOccurrences(
        of: #""entry": "main.js""#,
        with: #""columns": [{"id": "c", "title": "C"}], "entry": "main.js""#)
    let folder = try sandbox.install(
      "p", manifest: manifest,
      script: """
        ocelot.provideColumn("c", function (paths) {
          var out = {};
          try { ocelot.notify("from", "a column"); out.notify = "sent"; } catch (e) { out.notify = e.message; }
          try { ocelot.openURL("https://example.com"); out.open = "sent"; } catch (e) { out.open = e.message; }
          return { "/a": out.notify + " | " + out.open };
        });
        ocelot.onCommand("t.run", function () {
          ocelot.openURL("https://example.com/one");
          try { ocelot.openURL("https://example.com/two"); } catch (e) { ocelot.log("info", "second: " + e.message); }
          ocelot.notify("from", "a command");
        });
        """)
    let rt = JSPluginRuntime(
      manifest: try PluginManifest.decode(Data(manifest.utf8)), folderURL: folder,
      services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let values = try await rt.columnValues(ColumnID("c"), paths: ["/a"], context: testContext)
    guard case .text(let text)? = values["/a"] else { return XCTFail("\(values)") }
    XCTAssertTrue(text.contains("notify: not from a column provider"), text)
    XCTAssertTrue(text.contains("openURL: not from a column provider"), text)
    XCTAssertTrue(recorder.notices.isEmpty)
    XCTAssertTrue(recorder.urls.isEmpty)

    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(
      recorder.urls.map(\.absoluteString), ["https://example.com/one"], "one link per command")
    XCTAssertNotNil(
      recorder.logs.first { $0.contains("second: openURL: a command may open 1 link") },
      "\(recorder.logs)")
    XCTAssertEqual(recorder.notices, ["from: a command"])
  }

  func testStorageIsThePluginsOwnAndSurvivesAReload() async throws {
    let script = """
      ocelot.onCommand("t.run", function () {
        var n = parseInt(ocelot.storage.get("runs") || "0", 10) + 1;
        ocelot.storage.set("runs", String(n));
        ocelot.storage.set("last", JSON.stringify({ when: n }));
        try { ocelot.storage.set("", "x"); } catch (e) { ocelot.log("info", "refused: " + e.message); }
        ocelot.log("info", "runs=" + ocelot.storage.get("runs") + " keys=" + ocelot.storage.keys().join(","));
      });
      """
    let first = try runtime(permissions: [], script: script)
    try await first.execute(CommandID("t.run"), context: testContext)
    await first.deactivate()
    let second = try runtime(permissions: [], script: script)
    try await second.execute(CommandID("t.run"), context: testContext)
    XCTAssertNotNil(
      recorder.logs.first { $0.hasSuffix("runs=2 keys=last,runs") }, "\(recorder.logs)")
    XCTAssertNotNil(recorder.logs.first { $0.contains("refused: storage: a key is 1…") })
    let file = sandbox.root.appendingPathComponent("PluginData/dev.test.plugin/storage.json")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: file.path), "in the plugin's own data folder")
  }

  func testInvalidateColumnIsForOwnColumnsFromCommandsOnly() async throws {
    let manifest = manifestJSON(permissions: [])
      .replacingOccurrences(
        of: #""entry": "main.js""#,
        with: #""columns": [{"id": "c", "title": "C"}], "entry": "main.js""#)
    let folder = try sandbox.install(
      "p", manifest: manifest,
      script: """
        ocelot.provideColumn("c", function (paths) {
          try { ocelot.invalidateColumn("c"); return { "/a": "sent" }; } catch (e) { return { "/a": e.message }; }
        });
        ocelot.onCommand("t.run", function () {
          ocelot.invalidateColumn("c", ["/x", "/y"]);
          ocelot.invalidateColumn("c");
          try { ocelot.invalidateColumn("other"); } catch (e) { ocelot.log("info", "refused: " + e.message); }
          try { ocelot.invalidateColumn("c", [1, 2]); } catch (e) { ocelot.log("info", "refused: " + e.message); }
        });
        """)
    let rt = JSPluginRuntime(
      manifest: try PluginManifest.decode(Data(manifest.utf8)), folderURL: folder,
      services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let values = try await rt.columnValues(ColumnID("c"), paths: ["/a"], context: testContext)
    XCTAssertEqual(
      values["/a"],
      .text("invalidateColumn: not from a column provider (columns are lookups, PLUGINS.md §6)"))
    XCTAssertTrue(recorder.invalidations.isEmpty)
    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(
      recorder.invalidations.map { "\($0.1):\($0.2 ?? ["*"])" },
      ["c:[\"/x\", \"/y\"]", "c:[\"*\"]"])
    XCTAssertNotNil(
      recorder.logs.first { $0.contains("refused: invalidateColumn: other is not a column") })
    XCTAssertNotNil(
      recorder.logs.first { $0.contains("refused: invalidateColumn: paths must be an array") })
  }

  func testSpawnArgumentsAreReadShallowlyAndMustBeStrings() async throws {
    let rt = try runtime(
      permissions: ["process.spawn:echo"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var deep = []; var node = deep;
          for (var i = 0; i < 5000; i++) { node.push([]); node = node[0]; }
          function attempt(args) { try { return ocelot.spawn("echo", args).error; } catch (e) { return e.message; } }
          var fine = ocelot.spawn("echo", ["a", "b"]);
          ocelot.log("info", "nested=" + attempt([deep]) + " many=" + attempt(new Array(300).fill("x")) + " fine=" + fine.stdout.trim());
        });
        """)
    try await rt.execute(CommandID("t.run"), context: testContext)
    let line = try XCTUnwrap(recorder.logs.last)
    XCTAssertTrue(line.contains("nested=spawn: args must be an array of at most 256 strings"), line)
    XCTAssertTrue(line.contains("many=spawn: args must be an array"), line)
    XCTAssertTrue(line.hasSuffix("fine=a b"), line)
  }

  // MARK: Hardening (G4)

  /// The top level runs lazily, often inside a column call on a plain
  /// directory load: it registers handlers; notify and spawn are refused there.
  func testTheTopLevelMayNotNotifyOrSpawn() async throws {
    let rt = try runtime(
      permissions: ["process.spawn:echo"],
      script: """
        try { ocelot.notify("Top", "level"); } catch (e) { ocelot.log("info", "refused " + e); }
        try { ocelot.spawn("echo", ["x"]); } catch (e) { ocelot.log("info", "spawn refused " + e); }
        ocelot.onCommand("t.run", function () { ocelot.notify("From", "command"); });
        """)
    try await rt.activate()
    XCTAssertTrue(recorder.notices.isEmpty, "\(recorder.notices)")
    XCTAssertTrue(recorder.logs.contains { $0.contains("refused") && $0.contains("script loads") })
    XCTAssertTrue(
      recorder.logs.contains { $0.contains("spawn refused") && $0.contains("only from a command") },
      "\(recorder.logs)")
    try await rt.execute(CommandID("t.run"), context: testContext)
    XCTAssertEqual(recorder.notices, ["From: command"])
    await rt.deactivate()
  }

  /// A link planted where the plugin's data folder belongs refuses storage;
  /// there is no fallback path that writes through it.
  func testStorageRefusesAPlantedDataFolderLink() async throws {
    let dataRoot = sandbox.root.appendingPathComponent("data", isDirectory: true)
    let elsewhere = sandbox.root.appendingPathComponent("elsewhere", isDirectory: true)
    try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: dataRoot.appendingPathComponent(PluginSeatbelt.folderName(for: "dev.test.plugin")),
      withDestinationURL: elsewhere)
    let folder = try sandbox.install(
      "p", manifest: manifestJSON(),
      script: #"ocelot.onCommand("t.run", function () { ocelot.storage.set("k", "v"); });"#)
    let rt = JSPluginRuntime(
      manifest: try PluginManifest.decode(Data(manifestJSON().utf8)), folderURL: folder,
      services: recorder.services,
      environment: RuntimeEnvironment(dataRoot: dataRoot, temporaryRoot: sandbox.temporaryRoot))
    do {
      try await rt.execute(CommandID("t.run"), context: testContext)
      XCTFail("storage through a planted link must fail")
    } catch PluginError.scriptError(let message) {
      XCTAssertTrue(message.contains("storage"), message)
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    await rt.deactivate()
  }
}

/// Runs `body` with a shorter command timeout (the production default is 10 s).
@MainActor
func withTimeoutOverride(_ seconds: TimeInterval, _ body: () async -> Void) async {
  let previous = PluginCatalog.commandTimeoutOverride
  PluginCatalog.commandTimeoutOverride = seconds
  await body()
  PluginCatalog.commandTimeoutOverride = previous
}
