import Foundation

/// How Ocelot signs in to a file server whose shares it lists (SMB, AFP).
public enum NetworkSignIn: Equatable, Sendable {
  /// What the system can do without asking: Kerberos (a Mac on the same
  /// account), or the server's guest-only access.
  case automatic
  case guest
  case user(name: String, password: String)
}

/// How a server's shares were reached: shown above them.
public enum NetworkConnectedAs: Equatable, Sendable {
  case guest
  /// Kerberos: an account the system already holds.
  case account
  /// The Apple Account this Mac and the server share.
  case appleAccount
  case user(String)
  /// Shown from memory: the server lists nothing until a share is mounted
  /// (`canUseAppleAccount`: it would let the Apple Account in through the system).
  case notConnected(canUseAppleAccount: Bool)
}

/// What the sign-in form says about guest access.
public enum NetworkGuestAccess: Equatable, Sendable {
  /// The server lets guests in and they were not tried: offer it.
  case offered
  /// Guests were tried and the server did not let them in this time: the
  /// form says so, with the status, and still offers another try.
  case refused(status: Int32)
  /// The server has no guest access.
  case unavailable
}

public enum NetworkServerError: Error, Equatable, LocalizedError {
  /// The server wants a name and password (`refused`: the status the last
  /// account got; `canUseAppleAccount`: the system could sign in with the Apple Account).
  case signInRequired(guest: NetworkGuestAccess, refused: Int32?, canUseAppleAccount: Bool)
  /// Any other failure, as the system's status code.
  case failed(status: Int32)

  public var errorDescription: String? {
    switch self {
    case .signInRequired(_, let refused, _):
      return refused.map(NetworkStatus.message(for:))
        ?? String(localized: "Sign in to see this computer’s shared folders.")
    case .failed(let status):
      return NetworkStatus.message(for: status)
    }
  }
}

/// Readable text for the status codes the system's network file code returns:
/// POSIX errors, a few of its own, and a cancelled sheet.
public enum NetworkStatus {
  /// The user closed the system's sheet: not an error to report.
  public static func isCancelled(_ status: Int32) -> Bool {
    status == userCancelled || status == ECANCELED
  }

  /// The server knows this name and password and does not take them. An
  /// account that is let in but may not list the shares is not one of these.
  public static func isWrongPassword(_ status: Int32) -> Bool { status == EAUTH }

  /// Another account can help: wrong or missing credentials, or no right.
  public static func isAuthentication(_ status: Int32) -> Bool {
    status == EAUTH || status == EACCES || status == EPERM || status == needsPasswordChange
  }

  /// Carbon's userCanceledErr, which the system's sheets still return.
  static let userCancelled: Int32 = -128
  /// ENETFSPWDNEEDSCHANGE, ENETFSACCOUNTRESTRICTED, ENETFSNOSHARESAVAIL (NetFS.h).
  static let needsPasswordChange: Int32 = -5045
  static let accountRestricted: Int32 = -5999
  static let noSharesAvailable: Int32 = -5998

  public static func message(for status: Int32) -> String {
    switch status {
    case EAUTH: return String(localized: "The name or password is wrong.")
    case EACCES, EPERM: return String(localized: "This account has no access to the server.")
    case needsPasswordChange:
      return String(localized: "The server asks for a new password. Change it on the server first.")
    case accountRestricted: return String(localized: "The server does not let this account in now.")
    case noSharesAvailable:
      return String(localized: "The server shares no folders with this account.")
    case EPIPE, ECONNRESET:
      return String(localized: "The server closed the connection. Try again.")
    case ECONNREFUSED:
      return String(localized: "The server refused the connection. Is file sharing on?")
    case ETIMEDOUT: return String(localized: "The server did not answer.")
    case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN:
      return String(localized: "The server cannot be reached from this network.")
    case ENOENT: return String(localized: "The server or the shared folder was not found.")
    case userCancelled, ECANCELED: return String(localized: "The connection was cancelled.")
    default:
      let text = String(cString: strerror(status))
      return String(localized: "Couldn’t connect (\(status): \(text)).")
    }
  }
}

/// One shared folder of a server, as the system lists it.
public struct NetworkShare: Equatable, Sendable {
  /// The share's name on the server: what its address and the remembered
  /// names use.
  public let name: String
  /// What the row shows: the server's display name when it sent one.
  public let displayName: String
  /// Where it is mounted already, if it is.
  public let mountPath: String?

  public init(name: String, displayName: String? = nil, mountPath: String?) {
    self.name = name
    self.displayName = displayName ?? name
    self.mountPath = mountPath
  }

  /// More shares than any server offers a person; a hostile list stops here.
  public static let maxShares = 1_000
  /// A share name longer than this is not a folder anyone types.
  public static let maxNameLength = 255

  /// The folders worth showing from the system's share list (name → its
  /// attributes): no hidden or administrative shares (`C$`, `IPC$`), no
  /// printers, no names that cannot be a path component. Sorted as the user
  /// reads names (localized, numbers in order).
  public static func shares(from sharepoints: [String: [String: Any]]) -> [NetworkShare] {
    let shown = sharepoints.compactMap { name, attributes -> NetworkShare? in
      let flagged = { (key: String) in (attributes[key] as? Bool) ?? false }
      guard isShareName(name), !name.hasSuffix("$"), !flagged(Keys.isHidden), !flagged(Keys.printer)
      else { return nil }
      // The display name is the server's text: a label, never the address, and
      // only when it passes the same checks as a name.
      let display = (attributes[Keys.displayName] as? String).flatMap { isShareName($0) ? $0 : nil }
      return NetworkShare(
        name: name, displayName: display, mountPath: attributes[Keys.mountPath] as? String)
    }
    return Array(
      shown.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        .prefix(maxShares))
  }

  /// One path component a person could type.
  static func isShareName(_ text: String) -> Bool {
    !text.isEmpty && text.count <= maxNameLength && !text.contains("/")
  }

  /// The keys of the system's share list (NetFS.h).
  public enum Keys {
    public static let isHidden = "IsHidden"
    public static let printer = "PrinterShare"
    public static let displayName = "DisplayName"
    public static let mountPath = "MountPath"
  }

  /// The folder item a server's listing shows: the mount point when mounted
  /// (it is a folder like any other), else the share's address, which the
  /// pane mounts when it is opened.
  public func item(onServer server: URL) -> FileItem? {
    let url: URL
    if let mountPath {
      url = URL(fileURLWithPath: mountPath, isDirectory: true)
    } else {
      guard let shareURL = NetworkServer.shareURL(server, share: name) else { return nil }
      url = shareURL
    }
    return FileItem(
      url: url, name: displayName, isDirectory: true,
      kindDescription: String(localized: "Shared Folder"))
  }
}

/// Server and share addresses (`smb://host/`, `smb://host/share`).
public enum NetworkServer {
  /// The kinds of server whose shares Ocelot lists itself; the others mount.
  public static let listedSchemes: Set<String> = ["smb", "afp"]

  /// `smb://Name._smb._tcp.local/` for a server found nearby. A Bonjour
  /// name holds spaces and dashes like "—" that a URL host cannot carry
  /// raw (URLComponents then yields no URL at all): it goes percent-encoded,
  /// the form the nearby browser hands to the system's network file code.
  public static func serverURL(scheme: String, host: String) -> URL? {
    guard NetworkMountSchemes.isPlain(scheme), !host.isEmpty, !host.contains("/"),
      let encoded = host.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
    else { return nil }
    return URL(string: "\(scheme)://\(encoded)/")
  }

  public static func shareURL(_ server: URL, share: String) -> URL? {
    guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.path = "/" + share
    components.user = nil
    components.password = nil
    return components.url
  }

  /// "MacBook Pro — Studio" for `MacBook Pro — Studio._smb._tcp.local`.
  public static func displayName(ofHost host: String) -> String {
    guard let marker = host.range(of: "._") else { return host }
    let name = host[..<marker.lowerBound]
    return name.isEmpty ? host : String(name)
  }

  /// The key a sign-in is kept under: one per server, case-insensitive.
  public static func signInKey(scheme: String, host: String) -> String {
    scheme.lowercased() + "://" + host.lowercased()
  }
}

enum NetworkMountSchemes {
  /// Letters only: the scheme goes into a URL string as it is.
  static func isPlain(_ scheme: String) -> Bool {
    !scheme.isEmpty && scheme.allSatisfy { $0.isASCII && $0.isLetter }
  }
}
