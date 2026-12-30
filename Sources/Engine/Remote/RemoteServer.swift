import Foundation

/// A saved server: what the sidebar lists and the providers need
/// to reach it. Never a password — those live in the `CredentialStore`.
struct RemoteServer: Codable, Identifiable, Equatable, Sendable {
  enum Kind: String, Codable, CaseIterable, Sendable {
    case webdav, s3
  }

  var id: UUID
  var kind: Kind
  var name: String
  /// WebDAV: the base URL (`https://host/remote.php/dav/files/me/`).
  /// S3: the endpoint (`https://s3.example.com`), empty for the service's own regional hosts.
  var address: String
  /// WebDAV user, S3 access key id.
  var user: String
  /// Plain HTTP was confirmed by the user (WebDAV, or an S3 endpoint).
  var allowsInsecure: Bool
  /// S3: region, bucket (empty: every bucket the key may list).
  var region: String
  var bucket: String
  var created: Date

  init(
    id: UUID = UUID(), kind: Kind, name: String, address: String, user: String,
    allowsInsecure: Bool = false,
    region: String = "", bucket: String = "", created: Date = Date()
  ) {
    self.id = id
    self.kind = kind
    self.name = name
    self.address = address
    self.user = user
    self.allowsInsecure = allowsInsecure
    self.region = region
    self.bucket = bucket
    self.created = created
  }

  static let maxNameLength = 120
  static let maxAddressLength = 2_048
  /// A user name, region or bucket longer than these is not one.
  static let maxUserLength = 255
  static let maxRegionLength = 64
  static let maxBucketLength = 255

  var displayName: String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty
      ? (addressURL?.host ?? address) : String(trimmed.prefix(Self.maxNameLength))
  }

  var addressURL: URL? { URL(string: address) }

  /// The schemes of every URL a server's items can have.
  static let schemes: Set<String> = [
    WebDAVProvider.scheme, WebDAVProvider.insecureScheme, S3Provider.scheme,
  ]

  /// The pane URL of the server's top folder. WebDAV keeps the real host and
  /// base path (`davs://host/base/`); S3 names the server by its slug
  /// (`s3://my-bucket-server/`), since the host of a bucket means nothing to
  /// the user and an endpoint may serve many servers.
  var rootURL: URL? {
    switch kind {
    case .webdav:
      guard let base = addressURL, let host = base.host, let scheme = base.scheme?.lowercased()
      else { return nil }
      var components = URLComponents()
      components.scheme = scheme == "http" ? WebDAVProvider.insecureScheme : WebDAVProvider.scheme
      components.host = host
      components.port = base.port
      components.path = base.path.hasSuffix("/") ? base.path : base.path + "/"
      if components.path.isEmpty { components.path = "/" }
      return components.url
    case .s3:
      return URL(string: "\(S3Provider.scheme)://\(slug)/")
    }
  }

  /// Letters, digits and dashes from the name (an S3 host component); the
  /// id's first block when the name has none.
  var slug: String {
    let lowered = name.lowercased()
    var result = ""
    var lastWasDash = false
    for scalar in lowered.unicodeScalars {
      if scalar.properties.isAlphabetic && scalar.isASCII || ("0"..."9").contains(Character(scalar))
      {
        result.unicodeScalars.append(scalar)
        lastWasDash = false
      } else if !lastWasDash && !result.isEmpty {
        result.append("-")
        lastWasDash = true
      }
    }
    while result.hasSuffix("-") { result.removeLast() }
    return result.isEmpty ? String(id.uuidString.prefix(8)).lowercased() : String(result.prefix(63))
  }

  /// True when `url` is a folder of this server.
  func holds(_ url: URL) -> Bool {
    guard let root = rootURL, url.scheme == root.scheme, url.host == root.host,
      url.port == root.port
    else { return false }
    let base = root.path
    return base == "/" || url.path == base || url.path.hasPrefix(base) || url.path + "/" == base
  }
}

/// Why a server call failed, in words the alert can show.
enum RemoteError: Error, Equatable, LocalizedError {
  case insecureRefused(String)
  case authenticationFailed(String)
  /// The server knows the account and does not let it do this.
  case forbidden
  /// The server asks for a name and password, and none is saved for it.
  case signInMissing(String)
  /// A proxy on the way asks for a sign-in; the server was not reached.
  case proxySignIn
  /// Signed requests are good for minutes: the two clocks differ by more.
  case clocksDiffer
  case server(status: Int, message: String)
  case malformedResponse(String)
  case notFound(String)
  case exists(String)
  case noServer(String)
  case tooLarge(String)
  /// A folder of more objects than one change takes on (`S3Client.maxListedKeys`).
  case tooManyObjects(String)
  /// Written by someone else between the listing and the change; left as it is.
  case changedMeanwhile(String)

  var errorDescription: String? {
    switch self {
    case .insecureRefused(let host):
      return String(
        localized:
          "“\(NameDirection.isolated(host))” uses an unencrypted connection, which this server was not allowed to. Edit the server to allow it."
      )
    case .authenticationFailed(let host):
      return String(
        localized:
          "“\(NameDirection.isolated(host))” did not accept the user name or password. Change the password from the server’s menu in the sidebar."
      )
    case .forbidden: return String(localized: "The server does not let this account do this.")
    case .signInMissing(let host):
      return String(
        localized:
          "“\(NameDirection.isolated(host))” asks for a user name and password. Edit the server to enter them."
      )
    case .proxySignIn:
      return String(localized: "The proxy server asks for a user name and password.")
    case .clocksDiffer:
      return String(
        localized:
          "The server refused the request because its clock and this Mac’s clock differ. Check the date and time of this Mac."
      )
    case .server(let status, let message):
      return message.isEmpty
        ? String(localized: "The server answered \(status).")
        : String(localized: "The server answered \(status): \(message)")
    case .malformedResponse(let what):
      return String(localized: "The server’s answer could not be read (\(what)).")
    case .notFound(let name):
      return String(localized: "“\(NameDirection.isolated(name))” is not on the server.")
    case .exists(let name):
      return String(localized: "“\(NameDirection.isolated(name))” already exists on the server.")
    case .noServer(let host):
      return String(localized: "“\(NameDirection.isolated(host))” is not a saved server.")
    case .tooLarge(let what):
      return String(localized: "The server’s answer is too large (\(what)).")
    case .tooManyObjects(let name):
      return String(
        localized:
          "“\(NameDirection.isolated(name))” holds more than \(S3Client.maxListedKeys) objects, more than Ocelot changes at once. Nothing was changed."
      )
    case .changedMeanwhile(let name):
      return String(
        localized:
          "“\(NameDirection.isolated(name))” changed on the server meanwhile, so it was left as it is."
      )
    }
  }
}
