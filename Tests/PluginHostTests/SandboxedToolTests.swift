import XCTest

/// `ocelot.spawn` runs tools under the plugin's Seatbelt profile: what they
/// can write, how much they can say, where they come from, and that nothing
/// runs when the launcher is missing.
@MainActor
final class SandboxedToolTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
  }
  override func tearDown() { sandbox.tearDown() }

  private func runtime(permissions: [String], script: String, launcher: String? = nil) throws
    -> JSPluginRuntime
  {
    let folder = try sandbox.install(
      "p", manifest: manifestJSON(permissions: permissions), script: script)
    let manifest = try PluginManifest.decode(Data(manifestJSON(permissions: permissions).utf8))
    var environment = RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot)
    if let launcher { environment.sandboxLauncherPath = launcher }
    return JSPluginRuntime(
      manifest: manifest, folderURL: folder, services: recorder.services, environment: environment)
  }

  private func context(selection: [String] = []) -> CommandContext {
    CommandContext(selectionPaths: selection, directoryPath: sandbox.root.path, paneID: "p")
  }

  private func logged(_ fragment: String) -> String? {
    recorder.logs.first { $0.contains(fragment) }
  }

  func testAShellWritesOnlyToThePluginsOwnFolders() async throws {
    let outside = sandbox.root.appendingPathComponent("outside.txt")
    let rt = try runtime(
      permissions: ["process.spawn:sh"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var r = ocelot.spawn("sh", ["-c", "touch \\"$1\\"; touch \\"$OCELOT_PLUGIN_DATA/d\\" \\"$TMPDIR/t\\"; echo ok", "sh", "\(outside.path)"]);
          ocelot.log("info", "out=" + r.stdout.trim() + " status=" + r.status);
        });
        """)
    try await rt.execute(CommandID("t.run"), context: context())
    XCTAssertNotNil(logged("out=ok status=0"), "\(recorder.logs)")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: sandbox.root.appendingPathComponent("PluginData/dev.test.plugin/d").path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: sandbox.root.appendingPathComponent("tmp/dev.test.plugin/t").path))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: outside.path), "a shell is no wider than the plugin")
  }

  func testAFloodOfOutputIsCappedAndTheToolStopped() async throws {
    let rt = try runtime(
      permissions: ["process.spawn:yes"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var r = ocelot.spawn("yes", []);
          ocelot.log("info", "len=" + r.stdout.length + " truncated=" + r.truncated + " error=" + r.error);
        });
        """)
    let started = Date()
    try await rt.execute(CommandID("t.run"), context: context())
    XCTAssertLessThan(
      Date().timeIntervalSince(started), SandboxedTool.timeout,
      "stopped at the cap, not at the deadline")
    let line = try XCTUnwrap(logged("truncated=true"), "\(recorder.logs)")
    XCTAssertTrue(line.contains("error=output exceeded"))
    let lengthField = try XCTUnwrap(
      line.components(separatedBy: " ").first { $0.hasPrefix("len=") })
    let length = try XCTUnwrap(Int(lengthField.dropFirst("len=".count)))
    XCTAssertLessThanOrEqual(length, SandboxedTool.maxOutput)
  }

  /// `sh -c 'sleep … & yes'`: the flood stops the tool, and the sleeper it
  /// left behind goes with it — the child leads its own process group.
  func testStoppingAToolStopsItsWholeProcessGroup() async throws {
    let tag = "6\(Int.random(in: 100...999))"
    let rt = try runtime(
      permissions: ["process.spawn:sh"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var r = ocelot.spawn("sh", ["-c", "sleep \(tag) & exec yes"]);
          ocelot.log("info", "truncated=" + r.truncated + " status=" + r.status);
        });
        """)
    try await rt.execute(CommandID("t.run"), context: context())
    XCTAssertNotNil(logged("truncated=true"), "\(recorder.logs)")
    let gone = await waitUntil { processes(matching: "sleep \(tag)$").isEmpty }
    XCTAssertTrue(gone, "the sleeper outlived its parent: \(processes(matching: "sleep \(tag)$"))")
  }

  /// A descendant that leaves the process group (`setsid`) and keeps stdout
  /// open outlives the kill; the host stops waiting for the pipe once the
  /// tool was given up on, instead of blocking the plugin's queue forever.
  func testAPipeHeldByADetachedDescendantDoesNotBlockTheHost() throws {
    // python3 can leave the process group; perl cannot even start under the
    // profile (its startup needs a sysctl write). The /usr/bin shim without
    // developer tools would offer to install them, so the real binary is required.
    // Called by its full path: through PATH the /usr/bin shim runs xcrun first,
    // which may rebuild its cache — a write the profile denies — and exit.
    let interpreters = [
      "/Library/Developer/CommandLineTools/usr/bin/python3",
      "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
    ]
    guard
      let python = interpreters.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    else {
      throw XCTSkip("python3 is not installed")
    }
    let tag = "7\(Int.random(in: 100...999))"
    func folder(_ name: String) throws -> URL {
      let url = sandbox.root.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }
    let seatbelt = try PluginSeatbelt(
      dataFolder: try folder("data"), temporaryFolder: try folder("tmp"),
      homeFolder: try folder("home"), allowsNetwork: false)
    let script =
      "'\(python)' -c 'import os, time; os.setsid(); time.sleep(60)  # detached \(tag)' & echo started"
    let started = Date()
    let result = SandboxedTool.run(
      URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], cwd: nil, seatbelt: seatbelt,
      launcherPath: PluginSeatbelt.launcherPath, timeout: 0.5)
    let elapsed = Date().timeIntervalSince(started)
    defer {
      let pgrep = Process()
      pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
      pgrep.arguments = ["-f", "detached \(tag)"]
      let pipe = Pipe()
      pgrep.standardOutput = pipe
      try? pgrep.run()
      pgrep.waitUntilExit()
      for pid in String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: "\n").compactMap({ pid_t($0) })
      {
        kill(pid, SIGKILL)  // the test's own leftover; the host is right not to wait for it
      }
    }
    XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "started")
    XCTAssertGreaterThanOrEqual(
      elapsed, 0.5 + SandboxedTool.killGrace,
      "waited for the deadline and the kill grace; status=\(result.status) stderr=\(result.stderr)")
    XCTAssertLessThan(elapsed, 0.5 + SandboxedTool.killGrace + 2, "then gave the pipe up")
  }

  func testSpawnFailsClosedWithoutTheLauncher() async throws {
    let marker = sandbox.root.appendingPathComponent("ran-unconfined")
    let rt = try runtime(
      permissions: ["process.spawn:touch"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var r = ocelot.spawn("touch", ["\(marker.path)"]);
          ocelot.log("info", "error=" + r.error + " status=" + r.status);
        });
        """, launcher: sandbox.root.appendingPathComponent("no-sandbox-exec").path)
    try await rt.execute(CommandID("t.run"), context: context())
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: marker.path), "never runs the tool directly")
    XCTAssertNotNil(logged("never run unconfined"), "\(recorder.logs)")
    XCTAssertNotNil(logged("status=-1"))
  }

  func testToolsComeFromTheFixedFoldersOnly() async throws {
    let rt = try runtime(
      permissions: ["process.spawn:no-such-tool-xyz"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var r = ocelot.spawn("no-such-tool-xyz", []);
          ocelot.log("info", "error=" + r.error);
        });
        """)
    try await rt.execute(CommandID("t.run"), context: context())
    XCTAssertNotNil(logged("was not found in /usr/bin"), "\(recorder.logs)")
    XCTAssertNil(SandboxedTool.resolve("../sh"))
    XCTAssertNil(SandboxedTool.resolve("sh;ls"))
    XCTAssertEqual(SandboxedTool.resolve("sh")?.path, "/bin/sh")
    XCTAssertEqual(
      ChildEnvironment.minimal["PATH"], SandboxedTool.searchDirectories.joined(separator: ":"),
      "tools and their children search the same fixed folders, never the user's PATH")
  }

  func testGitStatusWorksInsideTheSandbox() async throws {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else {
      throw XCTSkip("no git")
    }
    let repo = sandbox.root.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    for arguments in [
      ["init", "-q", "."], ["add", "."],
      ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init", "--allow-empty"],
    ] {
      let git = Process()
      git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      git.arguments = arguments
      git.currentDirectoryURL = repo
      // The user's git configuration and hooks stay out of the test.
      git.environment = [
        "HOME": sandbox.root.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
        "PATH": "/usr/bin:/bin",
      ]
      git.standardOutput = FileHandle.nullDevice
      git.standardError = FileHandle.nullDevice
      try git.run()
      git.waitUntilExit()
      guard git.terminationStatus == 0 else { throw XCTSkip("git is not usable here") }
    }
    try "new".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    let rt = try runtime(
      permissions: ["process.spawn:git"],
      script: """
        ocelot.onCommand("t.run", function (ctx) {
          var top = ocelot.spawn("git", ["rev-parse", "--show-toplevel"], ctx.directoryPath);
          var status = ocelot.spawn("git", ["status", "--porcelain", "--untracked-files=all"], ctx.directoryPath);
          ocelot.log("info", "top=" + top.status + " status=" + status.status + " out=" + status.stdout.trim());
        });
        """)
    try await rt.execute(
      CommandID("t.run"),
      context: CommandContext(selectionPaths: [], directoryPath: repo.path, paneID: "p"))
    XCTAssertNotNil(
      logged("top=0 status=0 out=?? new.txt"),
      "a read-only repository is enough for status: \(recorder.logs)")
  }

  func testSpawnedToolsNeedNetworkClientToConnect() async throws {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/nc") else {
      throw XCTSkip("no /usr/bin/nc")
    }
    let listener = try LoopbackListener()
    defer { listener.close() }
    let script = """
      ocelot.onCommand("t.run", function (ctx) {
        var r = ocelot.spawn("nc", ["-z", "-w", "2", "127.0.0.1", "\(listener.port)"]);
        ocelot.log("info", "nc status=" + r.status);
      });
      """
    try await runtime(permissions: ["process.spawn:nc"], script: script).execute(
      CommandID("t.run"), context: context())
    XCTAssertNil(logged("nc status=0"), "no socket without network.client: \(recorder.logs)")
    try await runtime(permissions: ["process.spawn:nc", "network.client"], script: script).execute(
      CommandID("t.run"), context: context())
    XCTAssertNotNil(logged("nc status=0"), "the same tool connects once granted")
  }

  /// A tool inside a column provider gets a share of the column's budget and
  /// says it timed out, instead of the plugin being marked unresponsive.
  func testAToolInAColumnTimesOutWithinTheColumnsBudget() async throws {
    PluginCatalog.columnTimeoutOverride = 0.8
    defer { PluginCatalog.columnTimeoutOverride = nil }
    let rt = try runtime(
      permissions: ["process.spawn:sleep"],
      script: """
        ocelot.provideColumn("c", function (paths) {
          var r = ocelot.spawn("sleep", ["5"]);
          var out = {}; out[paths[0]] = r.error || ("status " + r.status); return out;
        });
        """)
    let started = Date()
    let values = try await rt.columnValues(ColumnID("c"), paths: ["/a"], context: context())
    XCTAssertLessThan(Date().timeIntervalSince(started), 2.5, "not the 8 s command limit")
    guard case .text(let text)? = values["/a"] else { return XCTFail("\(values)") }
    XCTAssertTrue(text.contains("timed out after 0.6 s"), text)
    await rt.deactivate()
  }
}
