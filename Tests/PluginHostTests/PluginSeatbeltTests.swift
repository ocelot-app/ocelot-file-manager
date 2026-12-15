import XCTest

/// Runs probe scripts under the generated profile directly through
/// sandbox-exec; ProcessPluginRuntimeTests covers the wiring into launch().
final class PluginSeatbeltTests: XCTestCase {
  var sandbox: PluginSandbox!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
  }
  override func tearDown() {
    sandbox.tearDown()
  }

  private func folder(_ name: String) throws -> URL {
    let url = sandbox.root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// Laid out like the app's: the plugin's folders sit under roots that hold
  /// only plugin folders (the roots are closed by the profile, so the probe
  /// scripts and fixtures must live elsewhere in the sandbox).
  private func seatbelt(dataFolder: URL? = nil, home: URL? = nil, allowsNetwork: Bool = false)
    throws -> PluginSeatbelt
  {
    try PluginSeatbelt(
      dataFolder: try dataFolder ?? folder("PluginData/dev.test"),
      temporaryFolder: try folder("PluginTemp/dev.test"),
      homeFolder: try home ?? folder("home"), allowsNetwork: allowsNetwork)
  }

  /// Runs `script` confined; `environment` adds to the plugin environment.
  @discardableResult
  private func runConfined(
    _ script: String, under seatbelt: PluginSeatbelt,
    environment: [String: String] = [:]
  ) throws -> Int32 {
    let entry = sandbox.root.appendingPathComponent("probe-\(UUID().uuidString).sh")
    try ("#!/bin/sh\n" + script).write(to: entry, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: PluginSeatbelt.launcherPath)
    process.arguments = seatbelt.arguments(entry: entry.path)
    process.environment = ChildEnvironment.forPlugin(seatbelt).merging(environment) { _, added in
      added
    }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
  }

  private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  func testWritesStayInsideTheDataAndTemporaryFolders() throws {
    let belt = try seatbelt()
    let outside = try folder("outside")
    let victim = try sandbox.file("victim.txt", "keep me")
    try runConfined(
      """
      touch "$OCELOT_PLUGIN_DATA/d" "$TMPDIR/t"
      touch "$OUTSIDE/o"
      mkdir "$OUTSIDE/sub"
      rm -f "$VICTIM"
      echo changed > "$VICTIM"
      """, under: belt, environment: ["OUTSIDE": outside.path, "VICTIM": victim.path])
    XCTAssertTrue(exists(URL(fileURLWithPath: belt.dataFolder).appendingPathComponent("d")))
    XCTAssertTrue(exists(URL(fileURLWithPath: belt.temporaryFolder).appendingPathComponent("t")))
    XCTAssertFalse(exists(outside.appendingPathComponent("o")))
    XCTAssertFalse(exists(outside.appendingPathComponent("sub")))
    XCTAssertEqual(
      try String(contentsOf: victim, encoding: .utf8), "keep me", "neither deleted nor overwritten")
  }

  /// Every plugin's folders share two roots; a plugin reads and writes only
  /// its own pair, never a neighbour's cached token or file in flight.
  func testOtherPluginsFoldersAreUnreadable() throws {
    let belt = try seatbelt()
    let dataRoot = URL(fileURLWithPath: belt.dataRoot)
    let other = dataRoot.appendingPathComponent("dev.other", isDirectory: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try "token".write(to: other.appendingPathComponent("token"), atomically: true, encoding: .utf8)
    let otherTemp = URL(fileURLWithPath: belt.temporaryRoot).appendingPathComponent(
      "dev.other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherTemp, withIntermediateDirectories: true)
    try "inflight".write(
      to: otherTemp.appendingPathComponent("file"), atomically: true, encoding: .utf8)
    try "mine".write(
      to: URL(fileURLWithPath: belt.dataFolder).appendingPathComponent("own"), atomically: true,
      encoding: .utf8)
    try runConfined(
      """
      cat "$OTHER/token" && touch "$TMPDIR/read-other-data"
      ls "$DATA_ROOT" && touch "$TMPDIR/listed-root"
      cat "$OTHER_TMP/file" && touch "$TMPDIR/read-other-tmp"
      cat "$OCELOT_PLUGIN_DATA/own" && touch "$TMPDIR/read-own"
      """, under: belt,
      environment: ["OTHER": other.path, "DATA_ROOT": belt.dataRoot, "OTHER_TMP": otherTemp.path])
    let temp = URL(fileURLWithPath: belt.temporaryFolder)
    XCTAssertFalse(exists(temp.appendingPathComponent("read-other-data")))
    XCTAssertFalse(exists(temp.appendingPathComponent("listed-root")))
    XCTAssertFalse(exists(temp.appendingPathComponent("read-other-tmp")))
    XCTAssertTrue(exists(temp.appendingPathComponent("read-own")), "its own folder stays readable")
  }

  func testNetworkNeedsTheNetworkClientPermission() throws {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/nc") else {
      throw XCTSkip("no /usr/bin/nc")
    }
    let listener = try LoopbackListener()
    defer { listener.close() }
    let probe = "/usr/bin/nc -z -w 2 127.0.0.1 \(listener.port)"
    XCTAssertNotEqual(
      try runConfined(probe, under: seatbelt()), 0, "no socket without network.client")
    XCTAssertEqual(
      try runConfined(probe, under: seatbelt(allowsNetwork: true)), 0,
      "the same probe connects once granted, so the denial above is the profile's doing")
  }

  func testPrivateHomeAreasAreUnreadableOtherReadsStayOpen() throws {
    let home = try folder("home")
    let keychains = home.appendingPathComponent("Library/Keychains", isDirectory: true)
    try FileManager.default.createDirectory(at: keychains, withIntermediateDirectories: true)
    try "secret".write(
      to: keychains.appendingPathComponent("login.keychain-db"), atomically: true, encoding: .utf8)
    let ssh = home.appendingPathComponent(".ssh", isDirectory: true)
    try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
    try "key".write(to: ssh.appendingPathComponent("id_ed25519"), atomically: true, encoding: .utf8)
    try "note".write(to: home.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
    let belt = try seatbelt(home: home)
    try runConfined(
      """
      cat "$FAKE_HOME/Library/Keychains/login.keychain-db" && touch "$TMPDIR/read-keychain"
      cat "$FAKE_HOME/.ssh/id_ed25519" && touch "$TMPDIR/read-ssh"
      ls "$FAKE_HOME/Library/Keychains" && touch "$TMPDIR/listed-keychains"
      cat "$FAKE_HOME/note.txt" && touch "$TMPDIR/read-note"
      """, under: belt, environment: ["FAKE_HOME": home.path])
    let temporary = URL(fileURLWithPath: belt.temporaryFolder)
    XCTAssertFalse(exists(temporary.appendingPathComponent("read-keychain")))
    XCTAssertFalse(exists(temporary.appendingPathComponent("read-ssh")))
    XCTAssertFalse(exists(temporary.appendingPathComponent("listed-keychains")))
    XCTAssertTrue(
      exists(temporary.appendingPathComponent("read-note")), "ordinary reads stay allowed")
  }

  func testQuotesAndParenthesesInFolderNamesCannotChangeThePolicy() throws {
    let hostile = #"Data "q" (allow file-write* (subpath "/")) \ back=slash"#
    let data = try folder(hostile)
    let sibling = try folder(hostile + " sibling")
    let belt = try seatbelt(dataFolder: data)
    XCTAssertFalse(belt.profile.contains(hostile), "folders are parameters, never profile text")
    XCTAssertEqual(
      try runConfined(
        """
        touch "$OCELOT_PLUGIN_DATA/inside" || exit 3
        touch "$SIBLING/escaped" 2>/dev/null && exit 4
        touch "$OUTSIDE/escaped" 2>/dev/null && exit 5
        exit 0
        """, under: belt, environment: ["SIBLING": sibling.path, "OUTSIDE": sandbox.root.path]), 0)
    XCTAssertTrue(exists(data.appendingPathComponent("inside")))
    XCTAssertFalse(
      exists(sibling.appendingPathComponent("escaped")), "a name prefix is not a subpath")
    XCTAssertFalse(exists(sandbox.root.appendingPathComponent("escaped")))
  }

  func testFolderNameIsOneDistinctComponent() {
    XCTAssertEqual(PluginSeatbelt.folderName(for: "dev.example.tool"), "dev.example.tool")
    XCTAssertEqual(PluginSeatbelt.folderName(for: ".."), "%2E.")
    XCTAssertEqual(PluginSeatbelt.folderName(for: "."), "%2E")
    XCTAssertEqual(PluginSeatbelt.folderName(for: "a/../b"), "a%2F..%2Fb")
    XCTAssertNotEqual(
      PluginSeatbelt.folderName(for: "a/b"), PluginSeatbelt.folderName(for: "a%2Fb"))
    XCTAssertNotEqual(PluginSeatbelt.folderName(for: "a b"), PluginSeatbelt.folderName(for: "a_b"))
  }

  func testMakeFolderRefusesEmptyIDsAndPlantedSymlinks() throws {
    let root = try folder("PluginData")
    XCTAssertThrowsError(
      try PluginSeatbelt.makeFolder(for: "", in: root), "an empty id would name the root itself")
    let elsewhere = try folder("elsewhere")
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("dev.evil"), withDestinationURL: elsewhere)
    XCTAssertThrowsError(try PluginSeatbelt.makeFolder(for: "dev.evil", in: root))
    let made = try PluginSeatbelt.makeFolder(for: "dev.good", in: root)
    XCTAssertEqual(made.lastPathComponent, "dev.good")
  }

  func testNetworkRuleAppearsOnlyWithThePermission() throws {
    XCTAssertFalse(try seatbelt().profile.contains("allow network"))
    XCTAssertTrue(
      try seatbelt(allowsNetwork: true).profile.contains("(allow network-outbound (remote ip))"))
  }

  // MARK: Services and processes (each probe fails for the profile's reason only: the same calls succeed unconfined)

  /// Preferences are written through a system service, not a file: a
  /// file-write rule alone leaves them open — and the plugin consents used to live there.
  func testPreferencesCannotBeWrittenThroughTheSystemService() throws {
    // a file of the test's own, not a ~/Library domain
    let domain = sandbox.root.appendingPathComponent("seatbelt-prefs.plist").path
    let key = "probe-\(UUID().uuidString)"
    try runConfined("/usr/bin/defaults write '\(domain)' \(key) -bool true", under: seatbelt())
    XCTAssertNil(UserDefaults(suiteName: domain)?.object(forKey: key))
    XCTAssertFalse(FileManager.default.fileExists(atPath: domain))
  }

  func testClipboardKeychainAndLaunchdServicesAreOutOfReach() throws {
    let belt = try seatbelt()
    XCTAssertNotEqual(
      try runConfined("/usr/bin/pbpaste > /dev/null", under: belt), 0,
      "the clipboard may hold a password")
    XCTAssertNotEqual(
      try runConfined("/usr/bin/security list-keychains > /dev/null", under: belt), 0,
      "no keychain access, no credential prompt in Ocelot's name")
    XCTAssertNotEqual(
      try runConfined("/bin/launchctl list > /dev/null", under: belt), 0,
      "nothing outlives the sandbox through launchd")
    // The control proves the tools exist, without touching launchd or the keychain.
    XCTAssertEqual(
      try runUnconfined("test -x /bin/launchctl -a -x /usr/bin/security"), 0,
      "the failures above are the profile's, not a missing tool's")
  }

  func testSignalsReachOnlyTheChildsOwnProcesses() throws {
    let bystander = Process()
    bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
    bystander.arguments = ["30"]
    try bystander.run()
    defer { bystander.terminate() }
    let belt = try seatbelt()
    try runConfined("kill -TERM \(bystander.processIdentifier)", under: belt)
    usleep(300_000)
    XCTAssertTrue(bystander.isRunning, "another process of the user is not the plugin's to kill")
    XCTAssertEqual(
      try runConfined("sleep 5 & if kill $!; then exit 0; else exit 7; fi", under: belt), 0,
      "its own children stay under its control")
  }

  /// The plugin's temporary folder lives inside the user's; the user's holds
  /// Ocelot's own files in flight (extracted archives) and other apps', so it
  /// stays closed — UUID-named files included, the shape ImageIO writes.
  func testTheUsersTemporaryFolderAroundThePluginsIsNotWritable() throws {
    let belt = try seatbelt()
    let temporary = FileManager.default.temporaryDirectory
    let named = temporary.appendingPathComponent("ocelot-seatbelt-\(UUID().uuidString)")
    let uuid = temporary.appendingPathComponent(UUID().uuidString)
    defer { for url in [named, uuid] { try? FileManager.default.removeItem(at: url) } }
    try runConfined(
      "touch \"$NAMED\"; touch \"$UUID\"", under: belt,
      environment: ["NAMED": named.path, "UUID": uuid.path])
    XCTAssertFalse(exists(named))
    XCTAssertFalse(exists(uuid))
  }

  func testTheProfileNamesEveryDeniedService() throws {
    let profile = try seatbelt().profile
    for rule in [
      "(deny user-preference-write)", "(deny mach-register)", "com.apple.pasteboard.1",
      "com.apple.SecurityServer",
      "com.apple.xpc.launchd", "com.apple.tccd", "(deny signal)",
      "(allow signal (target children))",
      "(deny appleevent-send)", "(deny lsopen)", "(subpath (param \"DATA_ROOT\"))",
      "(subpath (param \"TEMP_ROOT\"))",
    ] {
      XCTAssertTrue(profile.contains(rule), rule)
    }
  }

  private func runUnconfined(_ script: String) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
  }
}
