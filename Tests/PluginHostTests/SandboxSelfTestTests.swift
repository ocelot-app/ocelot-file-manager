import XCTest

/// The debug self-test is the same evidence the user sees in Settings: every
/// headless probe must hold here, and a red line must say what ran.
final class SandboxSelfTestTests: XCTestCase {
  var sandbox: PluginSandbox!

  override func setUpWithError() throws { sandbox = try PluginSandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testEveryHeadlessProbeHolds() throws {
    // A home of its own: the probes must never aim at the real one, and
    // a broken profile would otherwise leave a file there.
    let home = sandbox.root.appendingPathComponent("home", isDirectory: true)
    try FileManager.default.createDirectory(
      at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
    var configuration = SandboxSelfTest.Configuration(
      dataRoot: sandbox.root.appendingPathComponent("PluginData", isDirectory: true),
      temporaryRoot: sandbox.root.appendingPathComponent("tmp", isDirectory: true))
    configuration.homeFolder = home
    configuration.preferenceDomain =
      sandbox.root.appendingPathComponent("selftest-prefs.plist").path
    let outcomes = SandboxSelfTest.run(configuration)
    XCTAssertEqual(outcomes.count, SandboxSelfTest.probes.count)
    let failed = outcomes.filter { $0.passed == false }
    XCTAssertTrue(failed.isEmpty, "\n" + SandboxSelfTest.report(failed))
    let judged = outcomes.filter { $0.passed != nil }
    XCTAssertGreaterThanOrEqual(
      judged.count, 11,
      "the headless probes were judged, not skipped:\n" + SandboxSelfTest.report(outcomes))
    for outcome in outcomes where outcome.expectation != .informational && outcome.passed == nil {
      XCTAssertTrue(outcome.detail.hasPrefix("skipped"), outcome.name)
    }
    XCTAssertTrue(outcomes.contains { $0.name.hasPrefix("Known limit: sips") && $0.passed == nil })
    XCTAssertEqual(
      SandboxSelfTest.without(
        "(a)\n(deny mach-lookup\n  (x)\n  (y))\n(b)", block: "(deny mach-lookup"), "(a)\n\n(b)")
    XCTAssertTrue(
      outcomes.contains { $0.name == "SSH keys are unreadable" && $0.passed == true },
      "judged against the fake home")
    XCTAssertTrue(
      outcomes.contains { $0.name == "Another plugin's data is unreadable" && $0.passed == true },
      SandboxSelfTest.report(outcomes))
    let dataRoot = sandbox.root.appendingPathComponent("PluginData", isDirectory: true)
    let siblings = (try? FileManager.default.contentsOfDirectory(atPath: dataRoot.path)) ?? []
    XCTAssertFalse(
      siblings.contains { $0.contains("other") },
      "the stand-in plugin's folder is removed: \(siblings)")
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: home.path).filter {
      $0.hasPrefix(".ocelot-selftest-")
    }
    XCTAssertEqual(leftovers, [], "nothing is left behind in the home folder")
    let written =
      UserDefaults(suiteName: configuration.preferenceDomain)?.persistentDomain(
        forName: configuration.preferenceDomain) ?? [:]
    XCTAssertTrue(
      written.keys.filter { $0.hasPrefix("probe-") }.isEmpty,
      "no preference was written: \(written)")
  }

  func testTheReportMarksEveryKind() {
    let lines = SandboxSelfTest.report([
      .init(name: "a", expectation: .denied, passed: true, detail: "exit 1"),
      .init(name: "b", expectation: .allowed, passed: false, detail: "exit 2"),
      .init(name: "c", expectation: .informational, passed: nil, detail: "works"),
      .init(name: "d", expectation: .denied, passed: nil, detail: "skipped: interactive"),
    ]).split(separator: "\n").map(String.init)
    XCTAssertEqual(lines.map { String($0.prefix(4)) }, ["PASS", "FAIL", "INFO", "SKIP"])
  }

  /// Without a loopback listener the network probes have nothing to reach:
  /// they skip instead of passing for the wrong reason.
  func testNetworkProbesSkipWithoutAListener() {
    let context = SandboxSelfTest.Context(
      home: "/h", userTemporary: "/t", marker: "m", bystanderPID: 0, listenerPort: nil,
      hostBundleID: nil, preferenceDomain: "d", preferenceKey: "k", otherPluginFile: "/f")
    let network = SandboxSelfTest.probes.filter { $0.name.contains("network.client") }
    XCTAssertEqual(network.count, 2)
    XCTAssertTrue(network.allSatisfy { $0.script(context) == nil })
  }
}
