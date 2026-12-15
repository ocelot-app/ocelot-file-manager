import CommonCrypto
import Foundation

/// The sign-ins of file servers whose shares Ocelot lists: in memory for
/// this run, in the Keychain when the user asked to remember them. A sign-in
/// the server rejected is forgotten, so the next listing asks again.
public final class NetworkSignIns: @unchecked Sendable {
  private let credentials: any CredentialStore
  private let lock = NSLock()
  // Guarded by `lock`.
  private var current: [String: NetworkSignIn] = [:]
  // Guarded by `lock`.
  private var connections: [String: NetworkConnectedAs] = [:]

  init(credentials: any CredentialStore) {
    self.credentials = credentials
  }

  /// The sign-in for a server: this run's, else the remembered one, else automatic.
  public func signIn(scheme: String, host: String) -> NetworkSignIn {
    let key = NetworkServer.signInKey(scheme: scheme, host: host)
    lock.lock()
    let known = current[key]
    lock.unlock()
    if let known { return known }
    guard let stored = try? credentials.secret(for: Self.id(for: key)),
      let remembered = Stored.decode(stored)
    else { return .automatic }
    return remembered
  }

  /// This run's choice at once; the Keychain write, which may block on a
  /// prompt, runs off the caller's thread (callers are on the main actor) and
  /// reports a failure to `onFailure`, so "Remember" never fails in silence.
  public func set(
    _ signIn: NetworkSignIn, scheme: String, host: String, remember: Bool,
    onFailure: (@Sendable (Error) -> Void)? = nil
  ) {
    let key = NetworkServer.signInKey(scheme: scheme, host: host)
    lock.lock()
    current[key] = signIn
    lock.unlock()
    guard remember, case .user = signIn, let secret = Stored.encode(signIn) else { return }
    let shown = NetworkServer.displayName(ofHost: host).prefix(CredentialLabel.maxServerNameLength)
    let label = CredentialLabel(
      name: String(localized: "Ocelot — \(String(shown))"),
      kind: scheme.lowercased() == "afp"
        ? String(localized: "AFP password") : String(localized: "SMB password"))
    let credentials = credentials
    let id = Self.id(for: key)
    Task.detached(priority: .userInitiated) {
      do {
        try credentials.setSecret(secret, for: id, label: label)
      } catch {
        onFailure?(error)
      }
    }
  }

  /// How the last listing of a server got in.
  public func connection(scheme: String, host: String) -> NetworkConnectedAs? {
    let key = NetworkServer.signInKey(scheme: scheme, host: host)
    lock.lock()
    defer { lock.unlock() }
    return connections[key]
  }

  public func noteConnected(_ connection: NetworkConnectedAs, scheme: String, host: String) {
    let key = NetworkServer.signInKey(scheme: scheme, host: host)
    lock.lock()
    connections[key] = connection
    lock.unlock()
  }

  /// This run's choice goes; a sign-in remembered in the Keychain stays.
  public func clearChoice(scheme: String, host: String) {
    let key = NetworkServer.signInKey(scheme: scheme, host: host)
    lock.lock()
    current[key] = nil
    lock.unlock()
  }

  /// The server said no: neither this run nor the Keychain offers it again.
  public func forget(scheme: String, host: String) {
    let key = NetworkServer.signInKey(scheme: scheme, host: host)
    lock.lock()
    current[key] = nil
    lock.unlock()
    try? credentials.removeSecret(for: Self.id(for: key))
  }

  /// A stable Keychain id for a server key (the store is keyed by UUID).
  static func id(for key: String) -> UUID {
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    let bytes = Array(key.utf8)
    _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
    var raw = Array(digest.prefix(16))
    raw[6] = (raw[6] & 0x0F) | 0x50  // a name-based UUID
    raw[8] = (raw[8] & 0x3F) | 0x80
    return UUID(
      uuid: (
        raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7], raw[8], raw[9], raw[10],
        raw[11], raw[12], raw[13], raw[14], raw[15]
      ))
  }

  /// A remembered user sign-in, as one Keychain secret.
  enum Stored {
    static func encode(_ signIn: NetworkSignIn) -> String? {
      guard case .user(let name, let password) = signIn,
        let data = try? JSONEncoder().encode(["user": name, "password": password])
      else { return nil }
      return String(data: data, encoding: .utf8)
    }

    static func decode(_ secret: String) -> NetworkSignIn? {
      guard let data = secret.data(using: .utf8),
        let fields = try? JSONDecoder().decode([String: String].self, from: data),
        let name = fields["user"], !name.isEmpty, let password = fields["password"]
      else { return nil }
      return .user(name: name, password: password)
    }
  }
}
