import XCTest

/// The `ocelot` shell command.
final class CommandLineToolTests: XCTestCase {
  var sandbox: Sandbox!
  let bundleID = AppIdentity.releaseBundleID
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func run(_ tool: String, _ arguments: [String], cwd: URL? = nil) throws -> (
    status: Int32, output: String
  ) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    if let cwd { process.currentDirectoryURL = cwd }
    let out = Pipe()
    process.standardOutput = out
    process.standardError = out
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  func testTheScriptIsValidShellAndHandsEveryPathToOpen() throws {
    let script = CommandLineTool.script(bundleIdentifier: bundleID)
    XCTAssertTrue(script.contains("exec /usr/bin/open -b \(bundleID) \"$@\""))
    // The same script with `open` replaced by printing its arguments, one per line.
    let probe = sandbox.root.appendingPathComponent("probe.sh")
    try script.replacingOccurrences(of: "exec /usr/bin/open -b \(bundleID)", with: "printf '%s\\n'")
      .write(to: probe, atomically: true, encoding: .utf8)
    XCTAssertEqual(try run("/bin/sh", ["-n", probe.path]).status, 0, "syntax")
    let paths = try run("/bin/sh", [probe.path, "a b", "-weird", "/tmp"]).output
    XCTAssertEqual(
      paths, "a b\n./-weird\n/tmp\n", "spaces kept, a leading dash never reads as an option")
    XCTAssertEqual(
      try run("/bin/sh", [probe.path], cwd: sandbox.root).output, ".\n",
      "no path: the current folder")
  }

  func testOnlyBundleIDCharactersReachTheScript() {
    let script = CommandLineTool.script(bundleIdentifier: "dev.x; rm -rf ~ $(id)")
    XCTAssertTrue(script.contains("open -b dev.xrm-rfid \"$@\""), script)
  }

  func testInstallWritesAnExecutableUpdatesItsOwnFileAndLeavesOthersAlone() throws {
    let bin = sandbox.root.appendingPathComponent("bin")
    XCTAssertEqual(CommandLineTool.status(in: bin, bundleIdentifier: bundleID), .notInstalled)
    let file = try CommandLineTool.install(into: bin, bundleIdentifier: bundleID)
    XCTAssertEqual(CommandLineTool.status(in: bin, bundleIdentifier: bundleID), .installed)
    let mode =
      try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(mode?.intValue, 0o755)

    XCTAssertEqual(
      CommandLineTool.status(in: bin, bundleIdentifier: "dev.other"), .outdated,
      "ours, another build")
    try CommandLineTool.install(into: bin, bundleIdentifier: "dev.other")
    XCTAssertEqual(CommandLineTool.status(in: bin, bundleIdentifier: "dev.other"), .installed)

    try "#!/bin/sh\necho mine\n".write(to: file, atomically: true, encoding: .utf8)
    XCTAssertEqual(CommandLineTool.status(in: bin, bundleIdentifier: bundleID), .occupied)
    XCTAssertThrowsError(try CommandLineTool.install(into: bin, bundleIdentifier: bundleID)) {
      error in
      XCTAssertEqual(error as? CommandLineTool.InstallError, .occupied(file))
    }
    XCTAssertEqual(
      try String(contentsOf: file, encoding: .utf8), "#!/bin/sh\necho mine\n",
      "someone else's file is kept")
  }
}
