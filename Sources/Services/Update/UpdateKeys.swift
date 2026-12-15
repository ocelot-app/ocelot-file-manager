import CryptoKit
import Foundation

/// The public halves of the keys that sign the update feed: base64 of the 32
/// raw bytes, as `scripts/update-feed.swift new-key` prints them. Two keys,
/// so a lost or exposed one can be replaced by a release the other signs.
/// The private halves never enter a repository or a build.
enum UpdateKeys {
  static let production: [String] = [
    "kZvEjuipc+Ag0jMESy3Fyyxf0cQxkYs5KRMeDa6jnN8=",  // primary: signs releases
    "c2JsuBl2tVCRDlGwOxAnE1Tr82q0kPuvyG7lKVS2gdE=",  // backup: kept offline
  ]
}

/// Accepts a feed signed with any one of its Ed25519 keys.
struct UpdateSignatureVerifier: UpdateSignatureVerifying {
  private let keys: [Curve25519.Signing.PublicKey]

  /// Entries that are not keys are dropped: with none left, nothing verifies.
  init(base64Keys: [String]) {
    keys = base64Keys.compactMap { text in
      Data(base64Encoded: text).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
    }
  }

  var hasKeys: Bool { !keys.isEmpty }

  func isValid(signature: Data, for payload: Data) -> Bool {
    keys.contains { $0.isValidSignature(signature, for: payload) }
  }
}
