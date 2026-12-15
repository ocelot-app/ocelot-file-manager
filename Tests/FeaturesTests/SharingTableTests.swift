import XCTest

/// The Sharing & Permissions table in the core (both editions): levels,
/// rows and the line above the table.
@MainActor
final class SharingTableTests: XCTestCase {
  func testLevelsMapOntoBitsLikeFinder() {
    let folder = AccessLevel.readOnly.modeChange(for: .others, isDirectory: true)
    XCTAssertEqual(folder.modeSet, 0o005, "a folder needs search to be read")
    XCTAssertEqual(folder.modeClear, 0o002)
    let file = AccessLevel.readWrite.modeChange(for: .group, isDirectory: false)
    XCTAssertEqual(file.modeSet, 0o060, "a file keeps its own execute bit")
    XCTAssertEqual(file.modeClear, 0)
    XCTAssertEqual(
      AccessLevel.level(of: POSIXMode(rawValue: 0o755), for: .others, isDirectory: true), .readOnly)
    XCTAssertEqual(
      AccessLevel.level(of: POSIXMode(rawValue: 0o733), for: .group, isDirectory: true), .writeOnly)
    XCTAssertNil(
      AccessLevel.level(of: POSIXMode(rawValue: 0o744), for: .others, isDirectory: true),
      "readable but not searchable: custom")
    XCTAssertEqual(
      AccessLevel.level(of: POSIXMode(rawValue: 0o744), for: .others, isDirectory: false), .readOnly
    )
    XCTAssertEqual(
      AccessLevel.level(of: POSIXMode(rawValue: 0o700), for: .others, isDirectory: true), .noAccess)

    let me = Principal(uuid: UUID(), kind: .user, name: "me")
    XCTAssertEqual(
      AccessLevel.level(of: ACLEntry(principal: me, rights: AccessLevel.readRights)), .readOnly)
    XCTAssertEqual(
      AccessLevel.level(
        of: ACLEntry(principal: me, rights: AccessLevel.readRights.union(AccessLevel.writeRights))),
      .readWrite)
    XCTAssertNil(
      AccessLevel.level(of: ACLEntry(principal: me, allow: false, rights: [.delete])),
      "deny entries are custom")
    XCTAssertNil(
      AccessLevel.level(of: ACLEntry(principal: me, rights: [.read, .write])),
      "a hand-made right set is custom")
    XCTAssertNil(AccessLevel.noAccess.rights, "No Access removes the entry")
  }

  func testTheLineAboveTheTableSaysWhatYouMayDo() throws {
    func line(_ read: Bool, _ write: Bool) -> String? {
      let item = FilePermissions(
        url: URL(fileURLWithPath: "/x"), isDirectory: false, ownerID: 1, ownerName: "a", groupID: 1,
        groupName: "g",
        snapshot: PermissionSnapshot(
          mode: POSIXMode(rawValue: 0o644), flags: [],
          hidesExtension: false),
        canChange: true, access: UserAccess(canRead: read, canWrite: write))
      return SharingRow.accessSummary([item])
    }
    XCTAssertEqual(line(true, true), String(localized: "You can read and write"))
    XCTAssertEqual(line(true, false), String(localized: "You can only read"))
    XCTAssertEqual(line(false, true), String(localized: "You can only write (Drop Box)"))
    XCTAssertEqual(line(false, false), String(localized: "You have no access"))
  }

}
