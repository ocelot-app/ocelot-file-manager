import XCTest

/// The Git Status demo plugin itself (PluginSDK/git-status) against a real repository.
@MainActor
final class GitStatusPluginTests: XCTestCase {
  private static let pluginFolder = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("PluginSDK/git-status", isDirectory: true)

  private var sandbox: PluginSandbox!
  private var recorder: Recorder!
  private var repo: URL!

  override func setUpWithError() throws {
    sandbox = try PluginSandbox()
    recorder = Recorder()
    // git names the root of a repository by its real path.
    repo = URL(fileURLWithPath: try realPath(of: sandbox.root), isDirectory: true)
      .appendingPathComponent("repo", isDirectory: true)
    let nested = repo.appendingPathComponent("sub/deep", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try "new".write(
      to: nested.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    try makeRepository()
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

  // MARK: Helpers

  /// The names among `names` the plugin gives a badge in `folder`.
  private func marks(in folder: String, names: [String]) async throws -> [String] {
    let manifest = try PluginManifest.decode(
      Data(contentsOf: Self.pluginFolder.appendingPathComponent("manifest.json")))
    let runtime = JSPluginRuntime(
      manifest: manifest, folderURL: Self.pluginFolder, services: recorder.services,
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

  private func makeRepository() throws {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else {
      throw XCTSkip("no git")
    }
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["init", "-q", "."]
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
    guard git.terminationStatus == 0 else { throw XCTSkip("git is not usable here") }
  }
}
