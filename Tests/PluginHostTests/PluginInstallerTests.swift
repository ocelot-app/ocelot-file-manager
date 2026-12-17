import XCTest

/// Settings ▸ Plugins ▸ Install Plugin…: a folder or a zip is staged and
/// checked out of sight, then put in place by one rename, or dropped.
@MainActor
final class PluginInstallerTests: XCTestCase {
  var sandbox: PluginSandbox!
  var recorder: Recorder!
  var catalog: PluginCatalog!
  /// Where a picked plugin lives before it is installed: outside Plugins.
  var downloads: URL!
  var trash: URL!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
    downloads = sandbox.root.appendingPathComponent("Downloads", isDirectory: true)
    trash = sandbox.root.appendingPathComponent("Trash", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    FileOperations.trashLocation = .folder(trash)
    catalog = PluginCatalog(
      pluginsDirectory: sandbox.pluginsDir, services: recorder.services,
      consentKey: sandbox.consentKey)
    catalog.scan()
  }

  override func tearDown() {
    FileOperations.trashLocation = .system
    sandbox.tearDown()
  }

  // MARK: Fixtures

  @discardableResult
  private func pluginFolder(
    _ name: String = "word-count", id: String = "dev.test.words", version: String = "1.0",
    permissions: [String] = [], runtime: String = "javascript"
  ) throws -> URL {
    let folder = downloads.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let manifest = manifestJSON(id: id, permissions: permissions, runtime: runtime)
      .replacingOccurrences(of: #""version": "0.1""#, with: #""version": "\#(version)""#)
    try manifest.write(
      to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    let entry = folder.appendingPathComponent("main.js")
    try "// plugin".write(to: entry, atomically: true, encoding: .utf8)
    if runtime == "process" {
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    }
    return folder
  }

  /// A zip of the folder itself, the way the system's Compress command makes it.
  private func zip(_ folder: URL) throws -> URL {
    let zip = downloads.appendingPathComponent(folder.lastPathComponent + ".zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-c", "-k", "--keepParent", folder.path, zip.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return zip
  }

  private var pluginsListing: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: sandbox.pluginsDir.path)) ?? [])
      .filter { $0 != PluginConsentStore.fileName }.sorted()
  }

  @discardableResult
  private func install(_ source: URL) async throws -> URL {
    _ = try await catalog.prepareInstall(from: source)
    return try await catalog.confirmInstall()
  }

  private func assertRefused(
    _ source: URL, file: StaticString = #filePath, line: UInt = #line,
    _ check: (Error) -> Void = { _ in }
  ) async {
    do {
      _ = try await catalog.prepareInstall(from: source)
      XCTFail("installed", file: file, line: line)
    } catch {
      check(error)
    }
    XCTAssertEqual(pluginsListing, [], "nothing is left in Plugins", file: file, line: line)
  }

  // MARK: Installing

  func testAFolderIsInstalledUnderItsIDAndTurnedOff() async throws {
    let source = try pluginFolder(permissions: ["selection.read"])
    let pending = try await catalog.prepareInstall(from: source)
    XCTAssertEqual(pending.manifest.id, "dev.test.words")
    XCTAssertEqual(pending.replacedVersions, [])
    XCTAssertFalse(pending.staysEnabled)
    XCTAssertTrue(catalog.plugins.isEmpty, "a staged plugin is not loaded")

    let installed = try await catalog.confirmInstall()
    XCTAssertEqual(installed.lastPathComponent, "dev.test.words")
    XCTAssertEqual(pluginsListing, ["dev.test.words"], "the staging folder is gone")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.status, .ok)
    XCTAssertFalse(plugin.isEnabled, "turning it on is the consent")
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the source stays")
  }

  func testAZipOfTheFolderIsInstalled() async throws {
    let archive = try zip(try pluginFolder())
    let installed = try await install(archive)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: installed.appendingPathComponent("main.js").path))
    XCTAssertEqual(catalog.plugins.map(\.id), ["dev.test.words"])
  }

  /// A package is a zip with the plugin's own extension, in any case; a
  /// process plugin keeps its executable entry through it.
  func testAPackageInstallsLikeAZip() async throws {
    let archive = try zip(try pluginFolder(runtime: "process"))
    let package = archive.deletingPathExtension().appendingPathExtension("OcelotPlugin")
    try FileManager.default.moveItem(at: archive, to: package)
    let installed = try await install(package)
    XCTAssertEqual(pluginsListing, ["dev.test.words"])
    XCTAssertTrue(
      FileManager.default.isExecutableFile(
        atPath: installed.appendingPathComponent("main.js").path),
      "the zip keeps the execute bit a FAT volume would lose")
    XCTAssertEqual(catalog.plugins.first?.status, .ok)
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false, "installed off, as always")
  }

  func testOpenedPackagesWaitTheirTurnInOrder() {
    let first = downloads.appendingPathComponent("a.ocelotplugin")
    let second = downloads.appendingPathComponent("b.ocelotplugin")
    catalog.requestInstall([first])
    catalog.requestInstall([second])
    XCTAssertEqual(catalog.takeInstallRequest(), first)
    XCTAssertEqual(catalog.takeInstallRequest(), second)
    XCTAssertNil(catalog.takeInstallRequest())
  }

  func testAStaleConsentDoesNotTurnOnAFreshInstall() async throws {
    let source = try pluginFolder(permissions: ["selection.read"])
    let manifest = try PluginCatalog.readManifest(in: source)
    // Even a consent naming exactly these files: it was not given to this install.
    let content = try PluginContentFingerprint.compute(folder: source, entry: manifest.entry)
    catalog.storeConsent(
      PluginConsent(permissions: manifest.permissionFingerprint, content: content),
      for: manifest.id)
    let pending = try await catalog.prepareInstall(from: source)
    XCTAssertFalse(pending.staysEnabled, "nothing with this id is installed now")
    try await catalog.confirmInstall()
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false)
  }

  // MARK: Replacing

  @discardableResult
  private func installedOldVersion(permissions: [String]) async throws -> URL {
    let old = try sandbox.install(
      "words-by-hand", manifest: manifestJSON(id: "dev.test.words", permissions: permissions),
      script: "")
    catalog.scan()
    catalog.setEnabled("dev.test.words", true)
    await catalog.consentsSettled()
    return old
  }

  func testAnUpdateWithTheSamePermissionsReplacesTheOldFolderAndStaysOn() async throws {
    let old = try await installedOldVersion(permissions: ["selection.read"])
    let data = PluginSeatbelt.dataRoot(besidePluginFolder: old)
      .appendingPathComponent(PluginSeatbelt.folderName(for: "dev.test.words"), isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try "kept".write(
      to: data.appendingPathComponent("storage.json"), atomically: true, encoding: .utf8)

    let pending = try await catalog.prepareInstall(
      from: try pluginFolder(version: "2.0", permissions: ["selection.read"]))
    XCTAssertEqual(pending.replacedVersions, ["0.1"])
    XCTAssertTrue(pending.staysEnabled)
    try await catalog.confirmInstall()

    XCTAssertEqual(pluginsListing, ["dev.test.words"])
    let trashed = try FileManager.default.contentsOfDirectory(atPath: trash.path)
    XCTAssertEqual(trashed, ["words-by-hand"], "the old version went to the Trash")
    let plugin = try XCTUnwrap(catalog.plugins.first)
    XCTAssertEqual(plugin.manifest.version, "2.0")
    XCTAssertTrue(plugin.isEnabled)
    let runs = await catalog.checkContent(of: plugin)
    XCTAssertTrue(runs, "the consent moved to the new files the user was shown")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: data.appendingPathComponent("storage.json").path),
      "the plugin's data is not part of its folder")
  }

  /// A consent filed under the id in another case, beside an installed
  /// plugin that is off, belongs to neither: the install stays off, and the
  /// stray consent goes.
  func testAConsentUnderTheIDInAnotherCaseDoesNotTurnOnAnInstall() async throws {
    try sandbox.install(
      "words-by-hand",
      manifest: manifestJSON(id: "dev.test.words", permissions: ["selection.read"]),
      script: "")
    catalog.scan()
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false)
    let source = try pluginFolder(id: "DEV.test.words", permissions: ["selection.read"])
    let manifest = try PluginCatalog.readManifest(in: source)
    let content = try PluginContentFingerprint.compute(folder: source, entry: manifest.entry)
    catalog.storeConsent(
      PluginConsent(permissions: manifest.permissionFingerprint, content: content),
      for: "DEV.test.words")

    let pending = try await catalog.prepareInstall(from: source)
    XCTAssertEqual(pending.replacedVersions, ["0.1"], "the same id in any case is replaced")
    XCTAssertFalse(pending.staysEnabled, "the plugin it replaces is off")
    try await catalog.confirmInstall()
    XCTAssertEqual(catalog.plugins.first?.isEnabled, false)
    XCTAssertNil(catalog.loadConsents()["DEV.test.words"], "the stray consent is gone")
  }

  func testAnUpdateAskingForMorePermissionsStartsTurnedOff() async throws {
    try await installedOldVersion(permissions: ["selection.read"])
    let pending = try await catalog.prepareInstall(
      from: try pluginFolder(permissions: ["selection.read", "file.readText"]))
    XCTAssertFalse(pending.staysEnabled)
    try await catalog.confirmInstall()
    XCTAssertEqual(catalog.plugins.map(\.isEnabled), [false])
  }

  func testAnIDDifferingOnlyInCaseReplacesTheInstalledPlugin() async throws {
    try await installedOldVersion(permissions: [])
    let pending = try await catalog.prepareInstall(from: try pluginFolder(id: "DEV.test.Words"))
    XCTAssertEqual(pending.replacedVersions, ["0.1"])
    try await catalog.confirmInstall()
    XCTAssertEqual(catalog.plugins.map(\.id), ["DEV.test.Words"])
  }

  func testANameHeldByAnotherFolderGetsAKeepBothName() async throws {
    try FileManager.default.createDirectory(
      at: sandbox.pluginsDir.appendingPathComponent("dev.test.words"),
      withIntermediateDirectories: true)
    let installed = try await install(try pluginFolder())
    XCTAssertEqual(installed.lastPathComponent, "dev.test.words 2")
  }

  // MARK: Refusing

  func testALinkInsideTheFolderIsRefused() async throws {
    let source = try pluginFolder()
    try FileManager.default.createSymbolicLink(
      atPath: source.appendingPathComponent("keys").path, withDestinationPath: "/etc")
    await assertRefused(source) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .link("keys"))
    }
  }

  func testALinkToTheFolderIsRefused() async throws {
    let link = downloads.appendingPathComponent("shortcut")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try pluginFolder())
    await assertRefused(link) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .link("shortcut"))
    }
  }

  func testAZipWithALinkIsRefused() async throws {
    let source = try pluginFolder()
    try FileManager.default.createSymbolicLink(
      atPath: source.appendingPathComponent("keys").path, withDestinationPath: "/etc")
    await assertRefused(try zip(source)) { error in
      XCTAssertEqual(error as? ZipUnpacker.Failure, .link("word-count/keys"))
    }
  }

  func testAFolderInsideThePluginsFolderIsRefused() async throws {
    let inside = try sandbox.install("here", manifest: manifestJSON(), script: "")
    do {
      _ = try await catalog.prepareInstall(from: inside)
      XCTFail("installed")
    } catch {
      XCTAssertEqual(error as? PluginInstaller.Failure, .alreadyInPlugins)
    }
    XCTAssertEqual(pluginsListing, ["here"])
    let parent = sandbox.pluginsDir.deletingLastPathComponent()
    do {
      _ = try await catalog.prepareInstall(from: parent)
      XCTFail("installed")
    } catch {
      XCTAssertEqual(error as? PluginInstaller.Failure, .alreadyInPlugins, "Plugins inside it")
    }
  }

  func testAFolderWithoutAManifestIsRefused() async throws {
    let source = try pluginFolder()
    try FileManager.default.removeItem(at: source.appendingPathComponent("manifest.json"))
    await assertRefused(source) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .noManifest)
    }
  }

  func testAManifestTheHostCannotLoadIsRefusedWithItsReason() async throws {
    let source = try pluginFolder()
    try manifestJSON(id: "dev.test.words", hostMin: "2.0", hostMax: "2").write(
      to: source.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    await assertRefused(source) { error in
      XCTAssertTrue(
        error.localizedDescription.contains("needs host API 2.0"), error.localizedDescription)
    }
  }

  func testTooManyFilesAreRefused() async throws {
    let source = try pluginFolder()
    for index in 0..<PluginInstaller.maxFiles {
      FileManager.default.createFile(
        atPath: source.appendingPathComponent("asset-\(index).txt").path, contents: nil)
    }
    await assertRefused(source) { error in
      XCTAssertEqual(error as? PluginInstaller.Failure, .tooManyFiles)
    }
  }

  func testHiddenFilesAreLeftOut() async throws {
    let source = try pluginFolder()
    try "junk".write(
      to: source.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
    let installed = try await install(source)
    let names = try FileManager.default.contentsOfDirectory(atPath: installed.path).sorted()
    XCTAssertEqual(names, ["main.js", "manifest.json"])
  }

  // MARK: Cancelling and leftovers

  func testCancelDropsTheStagedPlugin() async throws {
    _ = try await catalog.prepareInstall(from: try pluginFolder())
    XCTAssertEqual(pluginsListing.count, 1, "one hidden staging folder")
    catalog.cancelInstall()
    let gone = await waitUntil { self.pluginsListing.isEmpty }
    XCTAssertTrue(gone)
    do {
      try await catalog.confirmInstall()
      XCTFail("nothing was waiting")
    } catch {
      XCTAssertNotNil(error as? PluginCatalog.InstallFailure)
    }
  }

  func testAStagingFolderLeftByAnEarlierRunIsRemoved() async throws {
    let leftover = sandbox.pluginsDir.appendingPathComponent(
      PluginInstaller.stagingPrefix + "old", isDirectory: true)
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
    try await install(try pluginFolder())
    XCTAssertEqual(pluginsListing, ["dev.test.words"])
  }

  func testTheScanNeverSeesAStagedPlugin() async throws {
    _ = try await catalog.prepareInstall(from: try pluginFolder())
    catalog.scan()
    XCTAssertTrue(catalog.plugins.isEmpty)
    XCTAssertTrue(catalog.catalogLog.isEmpty, "a hidden staging folder is not even skipped")
  }
}
