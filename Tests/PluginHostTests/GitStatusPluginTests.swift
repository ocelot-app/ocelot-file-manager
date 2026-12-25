import XCTest

/// The Git Status demo plugin itself (PluginSDK/git-status) against a real repository.
@MainActor
final class GitStatusPluginTests: XCTestCase {
  private static let sourceFolder = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("PluginSDK/git-status", isDirectory: true)

  private var sandbox: PluginSandbox!
  private var recorder: Recorder!
  private var repo: URL!
  /// A copy: the host makes the plugin's data folder beside the folder of plugins.
  private var pluginFolder: URL!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
    pluginFolder = sandbox.pluginsDir.appendingPathComponent("git-status", isDirectory: true)
    try FileManager.default.copyItem(at: Self.sourceFolder, to: pluginFolder)
    // git names the root of a repository by its real path.
    repo = URL(fileURLWithPath: try realPath(of: sandbox.root), isDirectory: true)
      .appendingPathComponent("repo", isDirectory: true)
    let nested = repo.appendingPathComponent("sub/deep", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try "new".write(
      to: nested.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else {
      throw XCTSkip("no git")
    }
    guard try gitStatus(["init", "-q", "."]) == 0 else { throw XCTSkip("git is not usable here") }
  }
  override func tearDown() { sandbox.tearDown() }

  func testTheRootOfARepositoryMarksTheFolderOfAChange() async throws {
    let marked = try await marks(in: repo.path, names: ["sub"])
    XCTAssertEqual(marked, ["sub"])
  }

  func testAFolderInsideARepository() async throws {
    let marked = try await marks(in: repo.path + "/sub/deep", names: ["new.txt", "clean.txt"])
    XCTAssertEqual(marked, ["new.txt"])
  }

  func testARepositoryOpenedThroughASymbolicLink() async throws {
    let link = try link(to: repo)
    let marked = try await marks(in: link.path, names: ["sub"])
    XCTAssertEqual(marked, ["sub"])
  }

  func testAFolderOfARepositoryOpenedThroughASymbolicLink() async throws {
    let link = try link(to: repo.appendingPathComponent("sub", isDirectory: true))
    let folder = try await marks(in: link.path, names: ["deep"])
    XCTAssertEqual(folder, ["deep"])
    let file = try await marks(in: link.path + "/deep", names: ["new.txt"])
    XCTAssertEqual(file, ["new.txt"])
  }

  func testAFolderOutsideARepositoryHasNoMarks() async throws {
    let marked = try await marks(in: sandbox.root.path, names: ["repo"])
    XCTAssertEqual(marked, [])
  }

  /// git quotes and escapes such names unless it is told not to.
  func testNamesInAnyScriptAndWithAnySign() async throws {
    let names = [
      "тест.txt", "їжак.txt", "日本語.txt", "عربي.txt", "👩‍👩‍👧.txt", "naïve.txt", "with space.txt",
      "a \"quoted\" name.txt", "back\\slash.txt", "a -> b.txt", "tab\there.txt", "two\nlines.txt",
    ]
    for name in names { try addFile(name) }
    let marked = try await marks(in: repo.path, names: names + ["нет.txt"])
    XCTAssertEqual(marked, names)
  }

  /// "й" is one character or a letter with a sign over it; the disk keeps
  /// the form the file was made with, git answers with the first.
  func testBothUnicodeFormsOfAName() async throws {
    let composed = "йод é.txt".precomposedStringWithCanonicalMapping
    let decomposed = "край ü.txt".decomposedStringWithCanonicalMapping
    try addFile(composed)
    try addFile(decomposed)
    let marked = try await marks(in: repo.path, names: [composed, decomposed])
    XCTAssertEqual(marked, [composed, decomposed])
  }

  func testAFolderWithANameInAnotherScript() async throws {
    let folder = "Мой край".decomposedStringWithCanonicalMapping
    try addFile("тест.txt", in: folder)
    try addFile("plain.txt", in: folder)
    let above = try await marks(in: repo.path, names: [folder])
    XCTAssertEqual(above, [folder])
    let names = ["тест.txt", "plain.txt"]
    let inside = try await marks(in: repo.path + "/" + folder, names: names)
    XCTAssertEqual(inside, names)
  }

  /// A renamed file is listed with its old name after the new one.
  func testARenamedFileMarksTheNewNameOnly() async throws {
    try addFile("старый.txt")
    try git("add", ".")
    try git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "t")
    try git("mv", "старый.txt", "новый.txt")
    try addFile("после.txt")
    let marked = try await marks(in: repo.path, names: ["старый.txt", "новый.txt", "после.txt"])
    XCTAssertEqual(marked, ["новый.txt", "после.txt"])
  }

  /// A repository's own settings can name a program for git to run: opening
  /// a folder somebody else prepared must not start it.
  func testTheMonitorNamedInARepositoryIsNotRun() async throws {
    let mark = "monitor-ran"
    let monitor = try sandbox.file(
      "monitor.sh",
      """
      #!/bin/sh
      touch "${OCELOT_PLUGIN_DATA:-\(sandbox.root.path)}/\(mark)"
      """)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: monitor.path)
    try git("config", "core.fsmonitor", monitor.path)
    try git("status")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: sandbox.root.appendingPathComponent(mark).path),
      "git runs it when nobody forbids it")

    let marked = try await marks(in: repo.path, names: ["sub"])
    XCTAssertEqual(marked, ["sub"])
    let data = PluginSeatbelt.dataRoot(besidePluginFolder: pluginFolder)
      .appendingPathComponent("dev.ocelot.git-status", isDirectory: true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: data.path), "where the mark would be")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: data.appendingPathComponent(mark).path))
  }

  // MARK: Helpers

  private func addFile(_ name: String, in folder: String? = nil) throws {
    let parent = folder.map { repo.path + "/" + $0 } ?? repo.path
    try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    XCTAssertTrue(
      FileManager.default.createFile(atPath: parent + "/" + name, contents: Data(name.utf8)))
  }

  /// The names among `names` the plugin gives a badge in `folder`.
  private func marks(in folder: String, names: [String]) async throws -> [String] {
    let manifest = try PluginManifest.decode(
      Data(contentsOf: pluginFolder.appendingPathComponent("manifest.json")))
    let runtime = JSPluginRuntime(
      manifest: manifest, folderURL: pluginFolder, services: recorder.services,
      environment: RuntimeEnvironment(temporaryRoot: sandbox.temporaryRoot))
    let values = try await runtime.columnValues(
      ColumnID("gitstatus.state"), paths: names.map { folder + "/" + $0 },
      context: CommandContext(selectionPaths: [], directoryPath: folder, paneID: "p"))
    await runtime.deactivate()
    return names.filter { name in
      if case .badge? = values[folder + "/" + name] { return true }
      return false
    }
  }

  private func link(to target: URL) throws -> URL {
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    return link
  }

  private func realPath(of url: URL) throws -> String {
    guard let resolved = realpath(url.path, nil) else { throw CocoaError(.fileNoSuchFile) }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  private func git(_ arguments: String...) throws {
    XCTAssertEqual(try gitStatus(arguments), 0, "git \(arguments)")
  }

  /// Runs git in the repository and returns its exit status.
  private func gitStatus(_ arguments: [String]) throws -> Int32 {
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = arguments
    git.currentDirectoryURL = repo
    // The user's git configuration stays out of the test.
    git.environment = [
      "HOME": sandbox.root.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
      "PATH": "/usr/bin:/bin",
    ]
    git.standardOutput = FileHandle.nullDevice
    git.standardError = FileHandle.nullDevice
    try git.run()
    git.waitUntilExit()
    return git.terminationStatus
  }
}
