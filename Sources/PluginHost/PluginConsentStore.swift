import Foundation

/// What the user agreed to when they turned a plugin on: its permission set
/// and its files as they were (`PluginContentFingerprint`).
struct PluginConsent: Codable, Equatable, Sendable {
  var permissions: String
  var content: String
}

/// Which plugins the user enabled (PLUGINS.md §4): `plugin id → consent`, as
/// JSON next to the Plugins folder, signed with a key only Ocelot holds.
///
/// Never in UserDefaults: preferences are written through a system service,
/// which a sandboxed child reaches even when file writes are denied. The file
/// sits where no plugin may write (their folders are `PluginData/<id>` only),
/// but any other program running as the user can, so the consents carry an
/// HMAC-SHA256 under a key kept in the Keychain (`ConsentKeySource`): a file
/// written without that key enables nothing.
struct PluginConsentStore {
  let fileURL: URL
  /// A consent file is a few KB; anything larger is not ours.
  static let maxBytes = 256 * 1_024
  static let fileName = "plugin-consents.json"

  enum Problem: Error, Equatable {
    /// Oversized or not this format: a file from an earlier version, or junk.
    case damaged
    /// The signature does not match the consents, or the key that signed them is gone.
    case notSigned
  }

  private struct Signed: Codable {
    var consents: [String: PluginConsent]
    var signature: String
  }

  /// Beside the Plugins folder: `…/OcelotFM/plugin-consents.json`.
  init(pluginsDirectory: URL) {
    fileURL = pluginsDirectory.deletingLastPathComponent().appendingPathComponent(Self.fileName)
  }

  var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

  /// Empty when the file is missing (nothing consented yet). Throws when the
  /// file cannot be trusted, which the caller logs: a damaged or unsigned
  /// consent file disables every plugin, never enables one. `key` is nil when
  /// the Keychain has none, and then no file can be trusted.
  func load(key: Data?) throws -> [String: PluginConsent] {
    guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
      return [:]
    }
    guard size <= Self.maxBytes, let data = try? Data(contentsOf: fileURL),
      let signed = try? JSONDecoder().decode(Signed.self, from: data)
    else { throw Problem.damaged }
    guard let key, let expected = try? Self.signature(of: signed.consents, key: key),
      Self.constantTimeEqual(expected, signed.signature)
    else { throw Problem.notSigned }
    return signed.consents
  }

  func save(_ consents: [String: PluginConsent], key: Data) throws {
    let signed = Signed(consents: consents, signature: try Self.signature(of: consents, key: key))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    let data = try encoder.encode(signed)
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
  }

  /// Over the consents encoded with sorted keys: the same consents always give
  /// the same bytes, whatever order the file lists them in.
  static func signature(of consents: [String: PluginConsent], key: Data) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return SigV4.hex(SigV4.hmac(key, try encoder.encode(consents)))
  }

  /// Compares every character, so how long a comparison takes says nothing
  /// about how much of a forged signature was right.
  private static func constantTimeEqual(_ first: String, _ second: String) -> Bool {
    let left = Array(first.utf8)
    let right = Array(second.utf8)
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for (leftByte, rightByte) in zip(left, right) { difference |= leftByte ^ rightByte }
    return difference == 0
  }
}

/// Where the key that signs the consents comes from: the Keychain in the app
/// (`KeychainConsentKey`), a fixed key in tests. `load` returns nil when no
/// key exists yet; `create` makes and keeps one. Both may block (the Keychain
/// can ask the user): the catalog reads the key off the main actor first.
public struct ConsentKeySource: Sendable {
  let load: @Sendable () throws -> Data?
  let create: @Sendable () throws -> Data

  public init(
    load: @escaping @Sendable () throws -> Data?, create: @escaping @Sendable () throws -> Data
  ) {
    self.load = load
    self.create = create
  }

  public static func fixed(_ key: Data) -> ConsentKeySource {
    ConsentKeySource(load: { key }, create: { key })
  }

  /// No key at all: nothing can be signed, so every plugin stays off.
  public static let unavailable = ConsentKeySource(
    load: { nil }, create: { throw CocoaError(.featureUnsupported) })
}
