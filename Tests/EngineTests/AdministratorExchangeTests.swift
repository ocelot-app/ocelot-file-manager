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

  /// Runs the script the root shell would run, with the same arguments.
  private func runScript(installed: URL, new: URL) throws -> Int32 {
    let result = try ToolRunner.run(
      "/bin/sh",
      arguments: ["-c", AdministratorExchange.script, "ocelot-update", installed.path, new.path])
    return result.status
  }

  private var applicationsContents: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: applications.path).sorted()) ?? []
  }

  func testTheScriptPutsTheNewAppInPlaceAndLeavesNothingBeside() throws {
    let installed = try UpdateFixtures.makeApp(version: "1.0", in: applications, signed: false)
    let new = try UpdateFixtures.makeApp(version: "2.0", in: staging, signed: false)
    XCTAssertEqual(try runScript(installed: installed, new: new), 0)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "2.0")
    XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
    XCTAssertEqual(applicationsContents, [installed.lastPathComponent], "the previous app is gone")
  }

  func testAFailedMovePutsThePreviousAppBack() throws {
    let installed = try UpdateFixtures.makeApp(version: "1.0", in: applications, signed: false)
    let missing = staging.appendingPathComponent("Gone.app")
    XCTAssertNotEqual(try runScript(installed: installed, new: missing), 0)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "1.0")
    XCTAssertEqual(applicationsContents, [installed.lastPathComponent])
  }

  func testANewAppThatCannotBeTakenLeavesTheInstalledOneUntouched() throws {
    let installed = try UpdateFixtures.makeApp(version: "1.0", in: applications, signed: false)
    let new = try UpdateFixtures.makeApp(version: "2.0", in: staging, signed: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: staging.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging.path)
    }
    let before = try attributeChange(of: installed)
    XCTAssertNotEqual(try runScript(installed: installed, new: new), 0)
    XCTAssertEqual(try attributeChange(of: installed), before, "not even moved and put back")
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "1.0")
    XCTAssertEqual(applicationsContents, [installed.lastPathComponent])
  }

  /// A rename changes this date, so it tells whether an item was ever moved.
  private func attributeChange(of url: URL) throws -> Date? {
    var url = url
    url.removeAllCachedResourceValues()
    return try url.resourceValues(forKeys: [.attributeModificationDateKey])
      .attributeModificationDate
  }

  func testPathsWithQuotesAndSpacesStayArguments() throws {
    // Read as shell, the name would turn into another path and the moves would fail.
    let odd = root.appendingPathComponent("it's \"odd\" $(echo x) `echo y`", isDirectory: true)
    try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
    let installed = try UpdateFixtures.makeApp(version: "1.0", in: odd, signed: false)
    let new = try UpdateFixtures.makeApp(version: "2.0", in: staging, signed: false)
    XCTAssertEqual(try runScript(installed: installed, new: new), 0)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "2.0")
  }

  func testOsascriptGetsThePathsAndThePromptAsArgumentsOnly() throws {
    let installed = applications.appendingPathComponent("Ocelot.app")
    let new = staging.appendingPathComponent("Ocelot.app")
    let arguments = try AdministratorExchange.osascriptArguments(
      installed: installed, new: new, prompt: "Allow?")
    XCTAssertEqual(arguments.first, "-e")
    XCTAssertEqual(
      Array(arguments.suffix(4)),
      [AdministratorExchange.script, installed.path, new.path, "Allow?"])
    XCTAssertTrue(arguments[1].allSatisfy(\.isASCII), "the AppleScript is plain ASCII")
  }

  func testSomethingThatIsNotAnAppIsNeverHandedToRoot() {
    let folder = applications.appendingPathComponent("Utilities")
    let new = staging.appendingPathComponent("Ocelot.app")
    XCTAssertThrowsError(
      try AdministratorExchange.osascriptArguments(installed: folder, new: new, prompt: "Allow?"))
    XCTAssertThrowsError(
      try AdministratorExchange.osascriptArguments(
        installed: new, new: URL(fileURLWithPath: "/etc/hosts"), prompt: "Allow?"))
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
