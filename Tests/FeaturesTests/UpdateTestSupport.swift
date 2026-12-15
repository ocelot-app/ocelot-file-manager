import Foundation
import XCTest

/// A code signature that says what the test wants: who signed the running
/// app and who signed the download.
struct FakeCodeSignature: CodeSignatureChecking {
  var installedTeam: String? = "TEAM123456"
  var downloadedTeam: String? = "TEAM123456"

  func teamID(ofAppAt app: URL) -> String? { installedTeam }

  func check(appAt app: URL, bundleID: String, teamID: String?) throws {
    guard teamID == downloadedTeam else { throw UpdateError.codeSignatureInvalid }
  }
}

/// An installed app, the site it updates from (the URL stub) and a folder
/// for downloads, all inside one temp folder.
final class UpdateWorld {
  let root: URL
  let signer = UpdateTestSigner()
  let installedApp: URL
  let stagingRoot: URL
  var codeSignature: any CodeSignatureChecking = FakeCodeSignature()
  var acceptsUnsignedBuilds = false
  var systemVersion = "15.0"

  init(installedVersion: String = "1.0", signed: Bool = false) throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("UpdateWorld-\(UUID().uuidString)", isDirectory: true)
    let applications = root.appendingPathComponent("Applications", isDirectory: true)
    stagingRoot = root.appendingPathComponent("staging", isDirectory: true)
    try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    installedApp = try UpdateFixtures.makeApp(
      version: installedVersion, in: applications, signed: signed)
    StubURLProtocol.install { _ in StubURLProtocol.Reply(404) }
  }

  func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  var installedVersion: String? { UpdateFixtures.version(ofAppAt: installedApp) }

  /// Folders of downloads not cleaned up: none after a failure or a cancel.
  var stagingLeftovers: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path)) ?? []
  }

  /// The archive of an app in `version`, as a release would publish it.
  func archive(
    version: String, bundleID: String = UpdateFixtures.bundleID, signed: Bool = false
  ) throws -> Data {
    let source = root.appendingPathComponent("build-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: source) }
    let app = try UpdateFixtures.makeApp(
      version: version, bundleID: bundleID, in: source, signed: signed)
    return try UpdateFixtures.archive(of: app, in: root)
  }

  /// Puts a feed and an archive on the site. `announced` is the archive the
  /// feed describes, when that is not the one served.
  func publish(
    version: String, archive: Data, announced: Data? = nil,
    changing change: (inout [String: Any]) -> Void = { _ in }
  ) throws {
    var fields = UpdateFixtures.fields(version: version, archive: announced ?? archive)
    change(&fields)
    let feed = try signer.feedFile(fields)
    serve([UpdateFixtures.feedAddress: feed, UpdateFixtures.archiveAddress: archive])
  }

  func serve(_ files: [String: Data]) {
    StubURLProtocol.install { request in
      files[request.url.absoluteString].map { StubURLProtocol.Reply(200, body: $0) }
        ?? StubURLProtocol.Reply(404)
    }
  }

  var transport: UpdateTransport {
    UpdateTransport(
      userAgent: "OcelotFM/1.0 (macOS 15.0)", policy: .official,
      configuration: { StubURLProtocol.configuration() })
  }

  func configuration(currentVersion: String = "1.0") throws -> UpdateConfiguration {
    var configuration = UpdateConfiguration(
      feedURL: try XCTUnwrap(URL(string: UpdateFixtures.feedAddress)), urlPolicy: .official,
      bundleID: UpdateFixtures.bundleID, channel: UpdateFixtures.channel,
      currentVersion: try XCTUnwrap(AppVersion(currentVersion)),
      systemVersion: try XCTUnwrap(AppVersion(systemVersion)), installedApp: installedApp)
    configuration.acceptsUnsignedBuilds = acceptsUnsignedBuilds
    configuration.makeStagingFolder = { [stagingRoot] _ in
      let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      return folder
    }
    return configuration
  }

  func pipeline(currentVersion: String = "1.0") throws -> UpdatePipeline {
    UpdatePipeline(
      configuration: try configuration(currentVersion: currentVersion), transport: transport,
      verifier: signer, codeSignature: codeSignature)
  }
}

/// Asserts that `work` throws exactly `expected`.
func assertUpdateError<T>(
  _ expected: UpdateError, file: StaticString = #filePath, line: UInt = #line,
  _ work: () async throws -> T
) async {
  do {
    _ = try await work()
    XCTFail("expected \(expected), nothing was thrown", file: file, line: line)
  } catch {
    XCTAssertEqual(error as? UpdateError, expected, file: file, line: line)
  }
}
