import XCTest

/// The administrator's swap without the password: its shell script runs as
/// the test's own user, and osascript's answers are read from their text.
final class AdministratorExchangeTests: XCTestCase {
  private var root: URL!
  private var applications: URL!
  private var staging: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("AdministratorExchangeTests-\(UUID().uuidString)", isDirectory: true)
    applications = root.appendingPathComponent("Applications", isDirectory: true)
    staging = root.appendingPathComponent("staging", isDirectory: true)
    for folder in [applications, staging] {
      try FileManager.default.createDirectory(
        at: try XCTUnwrap(folder), withIntermediateDirectories: true)
    }
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  private func request(
    _ installed: URL, _ new: URL, version: String = "2.0",
    bundleID: String = UpdateFixtures.bundleID
  ) throws -> AdministratorExchange.Request {
    .init(
      installed: installed, new: new, version: try XCTUnwrap(AppVersion(version)),
      requirement: "identifier \"\(bundleID)\"")
  }

  /// Runs the script the root shell would run, with the same arguments.
  private func runScript(_ request: AdministratorExchange.Request) throws -> Int32 {
    try ToolRunner.run(
      "/bin/sh",
      arguments: ["-c", AdministratorExchange.script, "ocelot-update"]
        + AdministratorExchange.scriptArguments(request)
    ).status
  }

  private func makeApps() throws -> (installed: URL, new: URL) {
    (
      try UpdateFixtures.makeApp(version: "1.0", in: applications),
      try UpdateFixtures.makeApp(version: "2.0", in: staging)
    )
  }

  /// The swap is refused, and the installed app was not even moved and put back.
  private func assertRefused(
    _ request: AdministratorExchange.Request, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let before = try attributeChange(of: request.installed)
    XCTAssertNotEqual(try runScript(request), 0, message, file: file, line: line)
    XCTAssertEqual(
      try attributeChange(of: request.installed), before, message, file: file, line: line)
    XCTAssertEqual(
      UpdateFixtures.version(ofAppAt: request.installed), "1.0", message, file: file, line: line)
    XCTAssertEqual(
      applicationsContents, [request.installed.lastPathComponent], file: file, line: line)
  }

  /// A rename changes this date, so it tells whether an item was ever moved.
  private func attributeChange(of url: URL) throws -> Date? {
    var url = url
    url.removeAllCachedResourceValues()
    return try url.resourceValues(forKeys: [.attributeModificationDateKey])
      .attributeModificationDate
  }

  private var applicationsContents: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: applications.path).sorted()) ?? []
  }

  func testTheScriptPutsTheNewAppInPlaceAndLeavesNothingBeside() throws {
    let (installed, new) = try makeApps()
    XCTAssertEqual(try runScript(request(installed, new)), 0)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "2.0")
    XCTAssertEqual(applicationsContents, [installed.lastPathComponent], "the previous app is gone")
  }

  func testANewAppThatIsGoneOrUnreadableLeavesTheInstalledOneUntouched() throws {
    let (installed, new) = try makeApps()
    try assertRefused(request(installed, staging.appendingPathComponent("Gone.app")))
    let program = new.appendingPathComponent("Contents/MacOS/Program").path
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: program)
    try assertRefused(request(installed, new))
  }

  /// The app waits in a folder of the user's while the password is typed.
  func testAnAppChangedWhileThePasswordWasTypedIsRefused() throws {
    let (installed, new) = try makeApps()
    try assertRefused(request(installed, new, bundleID: "app.example.other"), "another app")
    try assertRefused(request(installed, new, version: "3.0"), "an older version, signed as well")
    let program = new.appendingPathComponent("Contents/MacOS/Program")
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: program)
    try assertRefused(request(installed, new), "a changed program")
    try assertRefused(
      request(
        installed,
        try UpdateFixtures.makeApp(named: "Plain.app", version: "2.0", in: staging, signed: false)),
      "no signature")
  }

  /// A signature says nothing about permissions, so root sets them itself.
  func testTheNewAppGetsTheOwnerOfTheOldOneAndNoSpecialPermissions() throws {
    let (installed, new) = try makeApps()
    var groups = [gid_t](repeating: 0, count: Int(NGROUPS_MAX))
    let count = Int(getgroups(Int32(groups.count), &groups))
    let current = try owner(of: installed).group
    let other = try XCTUnwrap(groups.prefix(max(count, 0)).first { $0 != current })
    XCTAssertEqual(chown(installed.path, getuid(), other), 0)
    let program = new.appendingPathComponent("Contents/MacOS/Program").path
    XCTAssertEqual(chmod(program, 0o6777), 0)
    try UpdateFixtures.run("/bin/chmod", ["+a", "everyone allow write", program])
    XCTAssertEqual(
      chflags(new.appendingPathComponent("Contents/Info.plist").path, UInt32(UF_IMMUTABLE)), 0)
    defer { chflags(new.appendingPathComponent("Contents/Info.plist").path, 0) }

    XCTAssertEqual(try runScript(request(installed, new)), 0)
    let placed = installed.appendingPathComponent("Contents/MacOS/Program")
    XCTAssertEqual(try owner(of: installed).group, other)
    XCTAssertEqual(try owner(of: placed).group, other)
    XCTAssertEqual(try owner(of: placed).mode, 0o755)
    let listing = try ToolRunner.run("/bin/ls", arguments: ["-le", placed.path]).stdout
    XCTAssertFalse(String(decoding: listing, as: UTF8.self).contains("allow"), "no ACL is left")
    let info = installed.appendingPathComponent("Contents/Info.plist")
    XCTAssertEqual(try info.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable, false)
  }

  private func owner(of url: URL) throws -> (group: gid_t, mode: mode_t) {
    var info = stat()
    XCTAssertEqual(lstat(url.path, &info), 0)
    return (info.st_gid, info.st_mode & 0o7777)
  }

  /// The new version is in place by then: a leftover is no reason to say the update failed.
  func testAPreviousAppThatCannotBeRemovedDoesNotFailTheUpdate() throws {
    let (installed, new) = try makeApps()
    let contents = installed.appendingPathComponent("Contents").path
    try UpdateFixtures.run("/bin/chmod", ["+a", "everyone deny delete_child", contents])
    defer { try? UpdateFixtures.run("/bin/chmod", ["-R", "-N", applications.path]) }
    XCTAssertEqual(try runScript(request(installed, new)), 0)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "2.0")
    XCTAssertEqual(applicationsContents.count, 2, "the leftover this test is about")
  }

  func testALockedPreviousAppIsRemoved() throws {
    let (installed, new) = try makeApps()
    let locked = installed.appendingPathComponent("Contents/Info.plist").path
    XCTAssertEqual(chflags(locked, UInt32(UF_IMMUTABLE)), 0)
    XCTAssertEqual(try runScript(request(installed, new)), 0)
    XCTAssertEqual(applicationsContents, [installed.lastPathComponent])
  }

  /// Through AppleScript, as in the app, only without asking for the password.
  func testPathsWithQuotesAndSpacesStayArguments() throws {
    // Read as shell, the name would turn into another path and the moves would fail.
    let odd = root.appendingPathComponent("it's \"odd\" $(echo x) `echo y`", isDirectory: true)
    try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
    let installed = try UpdateFixtures.makeApp(version: "1.0", in: odd)
    let new = try UpdateFixtures.makeApp(version: "2.0", in: staging)
    var arguments = try AdministratorExchange.osascriptArguments(
      request(installed, new), prompt: "Allow?")
    let asking = " with prompt (item 2 of argv) with administrator privileges"
    XCTAssertTrue(arguments[1].contains(asking))
    arguments[1] = arguments[1].replacingOccurrences(of: asking, with: "")
    let result = try ToolRunner.run("/usr/bin/osascript", arguments: arguments)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "2.0")
  }

  func testOsascriptGetsThePathsAndThePromptAsArgumentsOnly() throws {
    let installed = applications.appendingPathComponent("Ocelot.app")
    let new = staging.appendingPathComponent("Ocelot.app")
    let arguments = try AdministratorExchange.osascriptArguments(
      request(installed, new), prompt: "Allow?")
    XCTAssertEqual(arguments.first, "-e")
    XCTAssertEqual(
      Array(arguments.suffix(6)),
      [
        AdministratorExchange.script, "Allow?", installed.path, new.path,
        "identifier \"\(UpdateFixtures.bundleID)\"", "2.0",
      ])
    XCTAssertTrue(arguments[1].allSatisfy(\.isASCII), "the AppleScript is plain ASCII")
  }

  func testSomethingThatIsNotAnAppIsNeverHandedToRoot() {
    let folder = applications.appendingPathComponent("Utilities")
    let new = staging.appendingPathComponent("Ocelot.app")
    XCTAssertThrowsError(
      try AdministratorExchange.osascriptArguments(request(folder, new), prompt: "Allow?"))
    XCTAssertThrowsError(
      try AdministratorExchange.osascriptArguments(
        request(new, URL(fileURLWithPath: "/etc/hosts")), prompt: "Allow?"))
  }

  func testTheAnswersOfOsascriptAreReadAsTheyMean() {
    XCTAssertNil(AdministratorExchange.outcome(status: 0, stderr: "", timedOut: false))
    XCTAssertEqual(
      AdministratorExchange.outcome(
        status: 1, stderr: "execution error: User canceled. (-128)\n", timedOut: false),
      .installCancelled)
    XCTAssertEqual(
      AdministratorExchange.outcome(status: 1, stderr: "", timedOut: true), .installCancelled,
      "a dialog left alone withdraws the request")
    XCTAssertEqual(
      AdministratorExchange.outcome(
        status: 1, stderr: "execution error: mv: rename failed (1)\n", timedOut: false),
      .installFailed("execution error: mv: rename failed (1)"))
  }
}
