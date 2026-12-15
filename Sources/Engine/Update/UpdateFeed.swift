import Foundation

/// Checks the feed's signature. The keys live with the implementation; the
/// reader only asks whether these bytes were signed by one of them.
public protocol UpdateSignatureVerifying: Sendable {
  func isValid(signature: Data, for payload: Data) -> Bool
}

/// Which addresses the updater may ask: the feed, the archive it names and
/// every redirect on the way are held to the same rule.
public enum UpdateURLPolicy: Sendable, Equatable {
  /// HTTPS on the app's own site or one of its subdomains, default port, no
  /// credentials in the address.
  case official
  /// Files inside one folder, for trying an update without a server.
  case folder(URL)

  static let site = "getocelot.app"

  public func allows(_ url: URL) -> Bool {
    switch self {
    case .official:
      guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
        url.port == nil || url.port == 443, let host = url.host?.lowercased()
      else { return false }
      return host == Self.site || host.hasSuffix("." + Self.site)
    case .folder(let folder):
      guard url.isFileURL else { return false }
      let root = folder.standardizedFileURL.path
      return url.standardizedFileURL.path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
  }
}

/// Size limits for what the network hands over: a feed is a short text, and
/// nothing it announces is trusted before it fits.
public enum UpdateLimits {
  /// The signed feed: a few fields and the release notes.
  public static let feedBytes = 64 * 1_024
  public static let notesBytes = 16 * 1_024
  /// The app is some tens of megabytes; an archive beyond this is not it.
  public static let archiveBytes: Int64 = 512 * 1_024 * 1_024
  /// Ed25519 signatures are always this long.
  static let signatureBytes = 64
  static let sha256HexDigits = 64
}

/// A release as the signed feed announces it.
public struct UpdateFeed: Equatable, Sendable {
  public struct Archive: Equatable, Sendable {
    public let url: URL
    public let size: Int64
    /// Lowercase hex.
    public let sha256: String
  }

  public let version: AppVersion
  public let minimumSystem: AppVersion
  public let archive: Archive
  /// Release notes in the changelog's form: `- ` opens an entry.
  public let notes: String

  /// The only feed layout this reader knows.
  public static let format = 1

  /// What the reader insists on beyond a valid signature: the feed is for
  /// this app and this edition, and its addresses are ones the updater may ask.
  public struct Expectation: Sendable {
    public let bundleID: String
    public let channel: String
    public let urlPolicy: UpdateURLPolicy

    public init(bundleID: String, channel: String, urlPolicy: UpdateURLPolicy) {
      self.bundleID = bundleID
      self.channel = channel
      self.urlPolicy = urlPolicy
    }
  }

  /// The file on the server: the feed's bytes and the signature over exactly
  /// those bytes, so the two can never be published apart.
  private struct Envelope: Decodable {
    let payload: String
    let signature: String
  }

  private struct Payload: Decodable {
    struct Archive: Decodable {
      let url: String
      let size: Int64
      let sha256: String
    }
    let format: Int
    let bundleID: String
    let channel: String
    let version: String
    let minimumSystem: String
    let archive: Archive
    let notes: String
  }

  /// Reads the file a server sent. The signature is checked before a single
  /// field of the feed is looked at; then every field is validated.
  public static func read(
    _ file: Data, expecting expectation: Expectation, verifier: any UpdateSignatureVerifying
  ) throws -> UpdateFeed {
    guard file.count <= UpdateLimits.feedBytes else { throw UpdateError.feedTooLarge }
    guard let envelope = try? JSONDecoder().decode(Envelope.self, from: file),
      let payload = Data(base64Encoded: envelope.payload),
      let signature = Data(base64Encoded: envelope.signature)
    else { throw UpdateError.feedMalformed }
    guard signature.count == UpdateLimits.signatureBytes,
      verifier.isValid(signature: signature, for: payload)
    else { throw UpdateError.signatureInvalid }
    guard let fields = try? JSONDecoder().decode(Payload.self, from: payload) else {
      throw UpdateError.feedMalformed
    }
    return try UpdateFeed(fields, expecting: expectation)
  }

  private init(_ fields: Payload, expecting expectation: Expectation) throws {
    guard fields.format == Self.format, fields.bundleID == expectation.bundleID,
      fields.channel == expectation.channel
    else { throw UpdateError.feedNotForThisApp }
    guard let version = AppVersion(fields.version),
      let minimumSystem = AppVersion(fields.minimumSystem),
      fields.notes.utf8.count <= UpdateLimits.notesBytes,
      (1...UpdateLimits.archiveBytes).contains(fields.archive.size),
      Self.isSHA256(fields.archive.sha256), let url = URL(string: fields.archive.url)
    else { throw UpdateError.feedMalformed }
    guard expectation.urlPolicy.allows(url) else { throw UpdateError.addressNotAllowed }
    self.version = version
    self.minimumSystem = minimumSystem
    archive = Archive(url: url, size: fields.archive.size, sha256: fields.archive.sha256)
    notes = fields.notes
  }

  private static func isSHA256(_ text: String) -> Bool {
    text.utf8.count == UpdateLimits.sha256HexDigits
      && text.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
  }
}
