import XCTest

/// The system's code-signature check on bundles the test signs itself. They
/// carry no developer certificate, so the developer and notarization rules
/// are tested by what they refuse.
final class SystemCodeSignatureTests: XCTestCase {
  private var root: URL!
  private let signature = SystemCodeSignature()

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodeSignatureTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  func testAValidSignatureWithoutADeveloperPassesOnlyTheCheckWithoutATeam() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root)
    XCTAssertNil(signature.teamID(ofAppAt: app), "signed, but by no developer")
    XCTAssertNoThrow(
      try signature.check(appAt: app, bundleID: UpdateFixtures.bundleID, teamID: nil))
    XCTAssertThrowsError(
      try signature.check(appAt: app, bundleID: UpdateFixtures.bundleID, teamID: "ABCDE12345")
    ) { XCTAssertEqual($0 as? UpdateError, .codeSignatureInvalid) }
  }

  func testAnUnsignedAppIsRefused() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root, signed: false)
    XCTAssertNil(signature.teamID(ofAppAt: app))
    XCTAssertThrowsError(
      try signature.check(appAt: app, bundleID: UpdateFixtures.bundleID, teamID: nil))
  }

  func testAFileChangedAfterSigningIsRefused() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root)
    let program = app.appendingPathComponent("Contents/MacOS/Program")
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: program)
    XCTAssertThrowsError(
      try signature.check(appAt: app, bundleID: UpdateFixtures.bundleID, teamID: nil))
  }

  func testAFileAddedAfterSigningIsRefused() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root)
    let resources = app.appendingPathComponent("Contents/Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    try Data("extra".utf8).write(to: resources.appendingPathComponent("added.txt"))
    XCTAssertThrowsError(
      try signature.check(appAt: app, bundleID: UpdateFixtures.bundleID, teamID: nil))
  }

  func testAnotherAppsSignatureIsRefused() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", bundleID: "app.example.other", in: root)
    XCTAssertThrowsError(
      try signature.check(appAt: app, bundleID: UpdateFixtures.bundleID, teamID: nil))
  }

  func testAPathThatIsNotAnAppIsRefused() {
    let missing = root.appendingPathComponent("Missing.app")
    XCTAssertNil(signature.teamID(ofAppAt: missing))
    XCTAssertThrowsError(
      try signature.check(appAt: missing, bundleID: UpdateFixtures.bundleID, teamID: nil))
  }

  func testTheDeveloperRequirementIsOneTheSystemUnderstands() throws {
    for team in ["ABCDE12345", nil] {
      let text = try XCTUnwrap(
        signature.requirement(bundleID: "app.getocelot.OcelotFM", teamID: team))
      var requirement: SecRequirement?
      XCTAssertEqual(
        SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess, text)
    }
  }

  func testTextThatWouldChangeTheRequirementNeverReachesIt() {
    let hostileTeams = [
      "", "abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE\" or \"", "ABCDE 2345",
    ]
    for team in hostileTeams {
      XCTAssertNil(
        signature.requirement(bundleID: "app.getocelot.OcelotFM", teamID: team), team)
    }
    for bundleID in ["", "a\" or identifier \"b", "app getocelot", "app/getocelot"] {
      XCTAssertNil(signature.requirement(bundleID: bundleID, teamID: nil), bundleID)
    }
  }
}
