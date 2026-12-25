import Foundation
import Security

/// The key that signs the plugin consents (PluginConsentStore): 32 random
/// bytes in one generic-password item of the login Keychain. The Keychain
/// hands it to the app that made it without asking; any other program has to
/// get the user's permission first, so it cannot write consents that hold.
/// Not synchronized: consents belong to this Mac. Blocking (the Keychain may
/// ask the user): never on the main actor.
enum KeychainConsentKey {
  /// The released app's id in every build: the consents file is in the data
  /// folder all builds share, and a second key would make it look forged.
  static let service = "\(AppIdentity.releaseBundleID).plugin-consents"
  static let account = "consent-key"
  /// The size of an HMAC-SHA256 key that is as strong as the hash.
  static let keyBytes = 32

  static var source: ConsentKeySource {
    ConsentKeySource(load: { try load() }, create: { try create() })
  }

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  static func load() throws -> Data? {
    var lookup = query
    lookup[kSecReturnData as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw CredentialError.keychain(status) }
    guard let key = result as? Data, key.count == keyBytes else { return nil }
    return key
  }

  static func create() throws -> Data {
    var bytes = [UInt8](repeating: 0, count: keyBytes)
    let generated = SecRandomCopyBytes(kSecRandomDefault, keyBytes, &bytes)
    guard generated == errSecSuccess else { throw CredentialError.keychain(generated) }
    let key = Data(bytes)
    var add = query
    add[kSecValueData as String] = key
    add[kSecAttrLabel as String] = String(localized: "Ocelot File Manager plugin consents")
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let status = SecItemAdd(add as CFDictionary, nil)
    // Another launch made one meanwhile: that one signs.
    if status == errSecDuplicateItem, let existing = try load() { return existing }
    guard status == errSecSuccess else { throw CredentialError.keychain(status) }
    return key
  }
}
