import Foundation

/// Secrets for this process only: a `CredentialStore` that never touches the Keychain.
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
