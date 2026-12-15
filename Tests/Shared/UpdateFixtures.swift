import CryptoKit
import Foundation

/// A throw-away signing key and the feed files it signs.
struct UpdateTestSigner: UpdateSignatureVerifying {
  let key = Curve25519.Signing.PrivateKey()

  func isValid(signature: Data, for payload: Data) -> Bool {
    key.publicKey.isValidSignature(signature, for: payload)
  }

  /// The file a server would send for these fields.
  func feedFile(_ fields: [String: Any]) throws -> Data {
    let payload = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    return try Self.envelope(payload: payload, signature: try key.signature(for: payload))
  }

  static func envelope(payload: Data, signature: Data) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "payload": payload.base64EncodedString(), "signature": signature.base64EncodedString(),
    ])
  }
}

/// Feeds, apps and archives for the updater's tests, all inside the test's own folder.
enum UpdateFixtures {
  static let bundleID = "app.getocelot.updatetest"
  static let channel = "open"
  static let feedAddress = "https://getocelot.app/updates/open.json"
  static let archiveAddress = "https://getocelot.app/downloads/update.zip"
  static let expectation = UpdateFeed.Expectation(
    bundleID: bundleID, channel: channel, urlPolicy: .official)

  /// A feed's fields announcing `archive` as version `version`.
  static func fields(version: String = "2.0", archive: Data = Data([1, 2, 3])) -> [String: Any] {
    [
      "format": 1, "bundleID": bundleID, "channel": channel, "version": version,
      "minimumSystem": "14.4", "notes": "- One fix\n- Another `fix`",
      "archive": [
        "url": archiveAddress, "size": archive.count, "sha256": sha256(archive),
      ],
    ]
  }

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// A minimal app bundle; signed, it carries a valid signature without a developer.
  @discardableResult
  static func makeApp(
    named name: String = "Ocelot Test.app", version: String, bundleID: String = bundleID,
    in folder: URL, signed: Bool = true
  ) throws -> URL {
    let app = folder.appendingPathComponent(name)
    let programs = app.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
    let program = programs.appendingPathComponent("Program")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: program)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    let info: [String: Any] = [
      "CFBundleIdentifier": bundleID, "CFBundleExecutable": "Program",
      "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL",
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: app.appendingPathComponent("Contents/Info.plist"))
    if signed {
      try run("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", app.path])
    }
    return app
  }

  /// The archive a release publishes: the app folder itself at the top.
  static func archive(of app: URL, in folder: URL) throws -> Data {
    let zip = folder.appendingPathComponent("\(UUID().uuidString).zip")
    try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
    defer { try? FileManager.default.removeItem(at: zip) }
    return try Data(contentsOf: zip)
  }

  /// An archive of everything in `folder`, whatever that is.
  static func archive(ofContentsOf folder: URL, in scratch: URL) throws -> Data {
    let zip = scratch.appendingPathComponent("\(UUID().uuidString).zip")
    try run("/usr/bin/ditto", ["-c", "-k", folder.path, zip.path])
    defer { try? FileManager.default.removeItem(at: zip) }
    return try Data(contentsOf: zip)
  }

  static func version(ofAppAt app: URL) -> String? {
    (try? UpdatePackage.identity(ofAppAt: app))?.version.description
  }

  struct ToolFailure: Error {
    let tool: String
    let status: Int32
  }

  static func run(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw ToolFailure(tool: tool, status: process.terminationStatus)
    }
  }
}
