import XCTest

final class UpdatePackageTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("UpdatePackageTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  private func folder(_ name: String) throws -> URL {
    let url = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func unpack(_ archive: Data) throws -> URL {
    let file = root.appendingPathComponent("\(UUID().uuidString).zip")
    try archive.write(to: file)
    return try UpdatePackage.unpack(file, into: root.appendingPathComponent(UUID().uuidString))
  }

  func testAnArchiveOfOneAppUnpacksToThatApp() throws {
    let app = try UpdateFixtures.makeApp(version: "2.0", in: try folder("source"), signed: false)
    let unpacked = try unpack(try UpdateFixtures.archive(of: app, in: root))
    XCTAssertEqual(unpacked.lastPathComponent, "Ocelot Test.app")
    let identity = try UpdatePackage.identity(ofAppAt: unpacked)
    XCTAssertEqual(identity.bundleID, UpdateFixtures.bundleID)
    XCTAssertEqual(identity.version, try XCTUnwrap(AppVersion("2.0")))
  }

  func testAnArchiveWithAnythingBesideTheAppIsRefused() throws {
    let source = try folder("two")
    try UpdateFixtures.makeApp(version: "2.0", in: source, signed: false)
    try Data("extra".utf8).write(to: source.appendingPathComponent("README.txt"))
    let archive = try UpdateFixtures.archive(ofContentsOf: source, in: root)
    XCTAssertThrowsError(try unpack(archive)) {
      XCTAssertEqual($0 as? UpdateError, .archiveContentUnexpected)
    }
  }

  func testALinkNamedLikeAnAppIsRefused() throws {
    let elsewhere = try folder("elsewhere")
    let source = try folder("link")
    _ = try makeSymbolicLink("Ocelot Test.app", to: elsewhere.path, in: source)
    let archive = try UpdateFixtures.archive(ofContentsOf: source, in: root)
    XCTAssertThrowsError(try unpack(archive)) {
      XCTAssertEqual($0 as? UpdateError, .archiveContentUnexpected)
    }
  }

  func testAnArchiveWithoutAnAppIsRefused() throws {
    let file = try folder("file")
    try Data("not an app".utf8).write(to: file.appendingPathComponent("Ocelot Test.app"))
    XCTAssertThrowsError(try unpack(try UpdateFixtures.archive(ofContentsOf: file, in: root))) {
      XCTAssertEqual($0 as? UpdateError, .archiveContentUnexpected)
    }
    let plain = try folder("plain")
    try FileManager.default.createDirectory(
      at: plain.appendingPathComponent("NotAnApp"), withIntermediateDirectories: true)
    XCTAssertThrowsError(try unpack(try UpdateFixtures.archive(ofContentsOf: plain, in: root))) {
      XCTAssertEqual($0 as? UpdateError, .archiveContentUnexpected)
    }
  }

  func testBytesThatAreNotAnArchiveAreRefused() throws {
    XCTAssertThrowsError(try unpack(Data(repeating: 0x5A, count: 2_048))) {
      XCTAssertEqual($0 as? UpdateError, .unpackFailed)
    }
  }

  func testAnAppWithoutAReadableVersionHasNoIdentity() throws {
    let app = try UpdateFixtures.makeApp(version: "not a version", in: root, signed: false)
    XCTAssertThrowsError(try UpdatePackage.identity(ofAppAt: app)) {
      XCTAssertEqual($0 as? UpdateError, .archiveContentUnexpected)
    }
    let bare = try folder("Bare.app")
    XCTAssertThrowsError(try UpdatePackage.identity(ofAppAt: bare))
  }

  func testExchangePutsTheNewAppInPlaceAndKeepsTheOldOneAside() throws {
    let installed = try UpdateFixtures.makeApp(
      version: "1.0", in: try folder("Applications"), signed: false)
    let new = try UpdateFixtures.makeApp(version: "2.0", in: try folder("staging"), signed: false)
    try UpdatePackage.exchange(installed: installed, with: new)
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "2.0")
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: new), "1.0", "the previous app is not lost")
  }

  func testAFailedExchangeLeavesTheInstalledAppAsItWas() throws {
    let installed = try UpdateFixtures.makeApp(
      version: "1.0", in: try folder("Applications"), signed: false)
    let missing = root.appendingPathComponent("staging/Gone.app")
    XCTAssertThrowsError(try UpdatePackage.exchange(installed: installed, with: missing))
    XCTAssertEqual(UpdateFixtures.version(ofAppAt: installed), "1.0")
  }

  func testAnAppInAWritableFolderCanBeReplaced() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root, signed: false)
    XCTAssertNil(UpdatePackage.installBlocker(forAppAt: app))
  }

  func testAnAppInAWritableFolderNeedsNoAdministrator() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root, signed: false)
    XCTAssertFalse(UpdatePackage.needsAdministrator(toReplaceAppAt: app))
  }

  func testAnAppInAFolderTheUserMayNotChangeNeedsAnAdministratorNotTheSite() throws {
    let locked = try folder("locked")
    let app = try UpdateFixtures.makeApp(version: "1.0", in: locked, signed: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    }
    XCTAssertNil(UpdatePackage.installBlocker(forAppAt: app))
    XCTAssertTrue(UpdatePackage.needsAdministrator(toReplaceAppAt: app))
  }

  func testAnAppTheUserMayNotChangeNeedsAnAdministrator() throws {
    let app = try UpdateFixtures.makeApp(version: "1.0", in: root, signed: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
    }
    XCTAssertTrue(UpdatePackage.needsAdministrator(toReplaceAppAt: app))
  }

  func testAnAdministratorsUpdateIsPreparedWhereRootMayTakeIt() throws {
    let locked = try folder("locked")
    let app = try UpdateFixtures.makeApp(version: "1.0", in: locked, signed: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    }
    let staging = try UpdatePackage.makeStagingFolder(forAppAt: app)
    defer { try? FileManager.default.removeItem(at: staging) }
    XCTAssertFalse(staging.pathComponents.contains("TemporaryItems"), staging.path)
    let attributes = try FileManager.default.attributesOfItem(atPath: staging.path)
    XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700, "only this account may open it")
  }

  func testAnAppRunFromItsDownloadIsBlocked() {
    let translocated = URL(
      fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/ABCD/d/Ocelot File Manager.app")
    XCTAssertEqual(UpdatePackage.installBlocker(forAppAt: translocated), .translocated)
  }
}
