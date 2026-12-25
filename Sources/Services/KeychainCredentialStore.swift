import Foundation
import Security

enum CredentialError: Error, Equatable, LocalizedError {
  case keychain(OSStatus)
  /// Longer than any password: not stored, and the user is told.
  case tooLong
  var errorDescription: String? {
    switch self {
    case .keychain(let status):
      let text = SecCopyErrorMessageString(status, nil).map { String($0) } ?? String(status)
      return String(localized: "The Keychain refused: \(text)")
    case .tooLong:
      return String(localized: "The password is too long to store.")
    }
  }
}

/// The login Keychain, one generic-password item per server under the app's
/// service name, found by the server's id; the label and kind are only what
/// Keychain Access shows. Blocking (the Keychain may ask the user): never on
/// the main actor.
struct KeychainCredentialStore: CredentialStore {
  /// The released app's id in every build: the saved servers are in the data
  /// folder all builds share, and a server removed in one must not leave its
  /// password behind in another's item.
  static let service = "\(AppIdentity.releaseBundleID).servers"
  /// A password longer than this is not one; it is not stored.
  static let maxSecretBytes = 16 * 1_024

  private func query(_ serverID: UUID) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: serverID.uuidString,
    ]
  }

  private func attributes(_ label: CredentialLabel) -> [String: Any] {
    [
      kSecAttrLabel as String: label.name,
      kSecAttrDescription as String: label.kind,
    ]
  }

  func secret(for serverID: UUID) throws -> String? {
    var query = query(serverID)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw CredentialError.keychain(status) }
    guard let data = result as? Data, data.count <= Self.maxSecretBytes else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  func setSecret(_ secret: String, for serverID: UUID, label: CredentialLabel) throws {
    let base = query(serverID)
    let data = Data(secret.utf8)
    guard data.count <= Self.maxSecretBytes else { throw CredentialError.tooLong }
    var update = attributes(label)
    update[kSecValueData as String] = data
    let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var add = base.merging(update) { _, new in new }
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      let added = SecItemAdd(add as CFDictionary, nil)
      guard added == errSecSuccess else { throw CredentialError.keychain(added) }
      return
    }
    guard status == errSecSuccess else { throw CredentialError.keychain(status) }
  }

  /// Reads the attributes first (that never asks for the password) and
  /// writes only when they differ, so an up-to-date item is left alone.
  func relabel(_ serverID: UUID, label: CredentialLabel) throws {
    var lookup = query(serverID)
    lookup[kSecReturnAttributes as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let found = SecItemCopyMatching(lookup as CFDictionary, &result)
    if found == errSecItemNotFound { return }
    guard found == errSecSuccess else { throw CredentialError.keychain(found) }
    let current = result as? [String: Any]
    if current?[kSecAttrLabel as String] as? String == label.name,
      current?[kSecAttrDescription as String] as? String == label.kind
    {
      return
    }
    let status = SecItemUpdate(query(serverID) as CFDictionary, attributes(label) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CredentialError.keychain(status)
    }
  }

  func removeSecret(for serverID: UUID) throws {
    let status = SecItemDelete(query(serverID) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CredentialError.keychain(status)
    }
  }
}
