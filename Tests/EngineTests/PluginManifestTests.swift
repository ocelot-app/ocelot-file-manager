import XCTest

final class PluginManifestTests: XCTestCase {
  static let valid = """
    {
      "id": "dev.example.git-status",
      "name": "Git Status",
      "version": "1.0.0",
      "runtime": "javascript",
      "hostAPI": { "min": "0.9", "max": "1" },
      "permissions": ["process.spawn:git", "selection.read"],
      "commands": [
        { "id": "gitstatus.refresh", "title": "Refresh Git Status",
          "placement": "contextMenu",
          "availability": { "minSelection": 0, "schemes": ["file"] } }
      ],
      "columns": [ { "id": "gitstatus.state", "title": "Git", "width": 56 } ],
      "entry": "main.js"
    }
    """

  static let unknownPermission = """
    { "id": "dev.example.evil", "name": "Evil", "version": "0.1", "runtime": "process",
      "hostAPI": { "min": "0.9", "max": "1" },
      "permissions": ["network.fetch", "selection.read"], "entry": "evil" }
    """

  static let malformed = """
    { "id": "dev.example.broken", "name": "Broken", "version": "1", "runtime": "javascript",
    """

  func testValidManifestDecodes() throws {
    let m = try PluginManifest.decode(Data(Self.valid.utf8))
    XCTAssertEqual(m.id, "dev.example.git-status")
    XCTAssertEqual(m.runtime, .javascript)
    XCTAssertEqual(m.parsedPermissions, [.processSpawn(tool: "git"), .selectionRead])
    XCTAssertTrue(m.unknownPermissions.isEmpty && m.hasPlainEntryName)
    XCTAssertEqual(m.commands.first?.availability.minSelection, 0)
    XCTAssertEqual(m.columns.first?.width, 56)
    XCTAssertEqual(m.commands.first?.id, CommandID("gitstatus.refresh"))
  }

  func testUnknownPermissionFlagsManifestIncompatible() throws {
    let m = try PluginManifest.decode(Data(Self.unknownPermission.utf8))
    XCTAssertEqual(m.unknownPermissions, ["network.fetch"])
    XCTAssertNil(m.parsedPermissions)
  }

  func testMalformedJSONThrows() {
    XCTAssertThrowsError(try PluginManifest.decode(Data(Self.malformed.utf8)))
  }

  func testPermissionGrammarRejectsPathsFlagsAndNonsense() {
    for bad in [
      "file.write", "process.spawn:", "process.spawn:/usr/bin/git", "process.spawn:../sh",
      "process.spawn:bin/sh", "process.spawn:-rf",
      "process.spawn:.",
      "process.spawn:a b", "process.spawn:sh;rm",
      "process.spawn:" + String(repeating: "x", count: Permission.maxToolNameLength + 1),
      "app.open:", "app.open:Terminal", "app.open:.hidden", "app.open:com.apple.Terminal/..",
      "app.open:com apple",
    ] {
      XCTAssertNil(Permission(string: bad), bad)
    }
    XCTAssertEqual(Permission(string: "process.spawn:git")?.wireString, "process.spawn:git")
    XCTAssertEqual(Permission(string: "process.spawn:python3"), .processSpawn(tool: "python3"))
    XCTAssertEqual(Permission(string: "process.spawn:7z"), .processSpawn(tool: "7z"))
    XCTAssertEqual(Permission(string: "process.spawn:g++"), .processSpawn(tool: "g++"))
    XCTAssertEqual(
      Permission(string: "app.open:com.apple.Terminal"), .appOpen(bundleID: "com.apple.Terminal"))
    XCTAssertTrue(
      Permission.processSpawn(tool: "sh").summary.contains("any program"),
      "the consent list says what a shell is")
    XCTAssertFalse(Permission.processSpawn(tool: "git").summary.contains("any program"))
  }
}
