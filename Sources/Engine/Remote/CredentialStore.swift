import Foundation

/// Where server passwords and keys live: the Keychain in the app
/// (`KeychainCredentialStore`, Services), memory in tests. Keyed by the server's id; a server deleted takes its secret along.
protocol CredentialStore: Sendable {
  func secret(for serverID: UUID) throws -> String?
  /// Stores or replaces the secret, with the label Keychain Access shows.
  func setSecret(_ secret: String, for serverID: UUID, label: CredentialLabel) throws
  /// Brings a stored secret's label up to date; nothing stored, nothing to do.
  func relabel(_ serverID: UUID, label: CredentialLabel) throws
  func removeSecret(for serverID: UUID) throws
}

/// What Keychain Access shows for a server's secret, so a person can tell
/// the items apart. The app never looks an item up by it: the server's id
/// stays the key, so a rename never loses the secret.
struct CredentialLabel: Equatable, Sendable {
  /// "Ocelot — My NAS".
  let name: String
  /// "WebDAV password", "S3 secret access key".
  let kind: String

  /// Keychain Access shows the name on one line: a long one is cut.
  static let maxServerNameLength = 200

  init(name: String, kind: String) {
    self.name = name
    self.kind = kind
  }

  init(server: RemoteServer) {
    let shown = String(server.displayName.prefix(Self.maxServerNameLength))
    name = String(localized: "Ocelot — \(shown)")
    switch server.kind {
    case .webdav: kind = String(localized: "WebDAV password")
    case .s3: kind = String(localized: "S3 secret access key")
    }
  }
}

/// Secrets for this process only (tests).
final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var secrets: [UUID: String] = [:]
  private var labels: [UUID: CredentialLabel] = [:]

  init() {}

  func secret(for serverID: UUID) throws -> String? {
    lock.lock()
    defer { lock.unlock() }
    return secrets[serverID]
  }

  func label(for serverID: UUID) -> CredentialLabel? {
    lock.lock()
    defer { lock.unlock() }
    return labels[serverID]
  }

  func setSecret(_ secret: String, for serverID: UUID, label: CredentialLabel) throws {
    lock.lock()
    defer { lock.unlock() }
    secrets[serverID] = secret
    labels[serverID] = label
  }

  func relabel(_ serverID: UUID, label: CredentialLabel) throws {
    lock.lock()
    defer { lock.unlock() }
    if secrets[serverID] != nil { labels[serverID] = label }
  }

  func removeSecret(for serverID: UUID) throws {
    lock.lock()
    defer { lock.unlock() }
    secrets[serverID] = nil
    labels[serverID] = nil
  }
}
