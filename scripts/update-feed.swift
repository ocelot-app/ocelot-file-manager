// Signs and checks the update feed the app reads (Sources/Engine/Update), and
// keeps the signing keys. Run with `xcrun swift scripts/update-feed.swift`.
//
//   new-key NAME            make a key, keep it in the login Keychain, print its public half
//   public-key NAME         print the public half of a kept key
//   export-key NAME         print the private key, to copy into a password manager
//                           (a plain Terminal window only: see below)
//   import-key NAME         keep the private key read from standard input
//   delete-key NAME         remove a key from the Keychain (after export-key)
//   new-key-file FILE       make a key in a file instead: for trying the updater, never a release
//   make OPTIONS            write a signed feed (options below)
//   verify --feed FILE --public-key KEY [--public-key KEY …]
//
// make: --version V --minimum-system V --channel NAME --archive FILE --url ADDRESS
//       --notes FILE --output FILE, and --key NAME (Keychain) or --key-file FILE;
//       --bundle-id ID when it is not the app's.
//
// A key in the Keychain is stored so that every use asks for the login
// password: signing a release is rare, and nothing may do it silently.
// Answer that dialog with Allow, NEVER Always Allow. The program that reads
// the key is the Swift toolchain itself (swift-frontend), not this script:
// Always Allow trusts it for good, and from then on any Swift script run the
// same way, from any folder, reads the key without asking. If it was ever
// clicked, open Keychain Access, find "Ocelot update signing key (NAME)" and
// empty its Access Control list.
//
// The private key is never written into the repository or printed, except by
// export-key, which a person runs to make the offline copy. Run it in a plain
// Terminal window, never inside a recorded session or one an assistant reads
// (it would keep the key in its log), then clear the scrollback (Cmd-K) and
// close the window.

import CryptoKit
import Foundation
import Security

let keychainService = "app.getocelot.OcelotFM.update-signing"
let defaultBundleID = "app.getocelot.OcelotFM"
let feedFormat = 1

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

// MARK: Keys

func keychainQuery(_ name: String) -> [String: Any] {
  [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: keychainService,
    kSecAttrAccount as String: name,
  ]
}

func keepInKeychain(_ key: Curve25519.Signing.PrivateKey, name: String) throws {
  // No program on the list of trusted ones: each read asks for the password.
  var access: SecAccess?
  let label = "Ocelot update signing key (\(name))" as CFString
  guard SecAccessCreate(label, [] as CFArray, &access) == errSecSuccess, let access else {
    throw Failure("the Keychain refused to make an access list")
  }
  var item = keychainQuery(name)
  item[kSecAttrLabel as String] = label
  item[kSecValueData as String] = key.rawRepresentation
  item[kSecAttrAccess as String] = access
  let status = SecItemAdd(item as CFDictionary, nil)
  if status == errSecDuplicateItem {
    throw Failure("a key named \(name) is already in the Keychain; delete-key removes it")
  }
  guard status == errSecSuccess else { throw Failure("the Keychain refused the key: \(status)") }
}

func keyFromKeychain(_ name: String) throws -> Curve25519.Signing.PrivateKey {
  var query = keychainQuery(name)
  query[kSecReturnData as String] = true
  query[kSecMatchLimit as String] = kSecMatchLimitOne
  var found: CFTypeRef?
  let status = SecItemCopyMatching(query as CFDictionary, &found)
  guard status == errSecSuccess, let data = found as? Data else {
    throw Failure("no key named \(name) could be read from the Keychain: \(status)")
  }
  return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
}

func keyFromFile(_ path: String) throws -> Curve25519.Signing.PrivateKey {
  let text = try String(contentsOfFile: path, encoding: .utf8)
  return try key(fromBase64: text)
}

func key(fromBase64 text: String) throws -> Curve25519.Signing.PrivateKey {
  guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
    throw Failure("the key is not base64")
  }
  return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
}

func publicText(_ key: Curve25519.Signing.PrivateKey) -> String {
  key.publicKey.rawRepresentation.base64EncodedString()
}

// MARK: Feed

func sha256(ofFileAt path: String) throws -> (digest: String, size: Int64) {
  guard let handle = FileHandle(forReadingAtPath: path) else {
    throw Failure("cannot read \(path)")
  }
  defer { try? handle.close() }
  var hasher = SHA256()
  var size: Int64 = 0
  while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
    hasher.update(data: chunk)
    size += Int64(chunk.count)
  }
  return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), size)
}

func makeFeed(_ options: [String: [String]]) throws {
  func value(_ name: String) throws -> String {
    guard let value = options[name]?.last else { throw Failure("make needs --\(name)") }
    return value
  }
  let key: Curve25519.Signing.PrivateKey
  if let file = options["key-file"]?.last {
    key = try keyFromFile(file)
  } else {
    key = try keyFromKeychain(try value("key"))
  }
  let archive = try sha256(ofFileAt: try value("archive"))
  let notes = try String(contentsOfFile: try value("notes"), encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  let fields: [String: Any] = [
    "format": feedFormat,
    "bundleID": options["bundle-id"]?.last ?? defaultBundleID,
    "channel": try value("channel"),
    "version": try value("version"),
    "minimumSystem": try value("minimum-system"),
    "archive": ["url": try value("url"), "size": archive.size, "sha256": archive.digest],
    "notes": notes,
  ]
  let payload = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
  let envelope = [
    "payload": payload.base64EncodedString(),
    "signature": try key.signature(for: payload).base64EncodedString(),
  ]
  let file = try JSONSerialization.data(
    withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys])
  try file.write(to: URL(fileURLWithPath: try value("output")), options: .atomic)
  print("signed with \(publicText(key))")
}

func verifyFeed(_ options: [String: [String]]) throws {
  guard let path = options["feed"]?.last, let keys = options["public-key"], !keys.isEmpty else {
    throw Failure("verify needs --feed and at least one --public-key")
  }
  let file = try Data(contentsOf: URL(fileURLWithPath: path))
  guard let envelope = try JSONSerialization.jsonObject(with: file) as? [String: String],
    let payload = envelope["payload"].flatMap({ Data(base64Encoded: $0) }),
    let signature = envelope["signature"].flatMap({ Data(base64Encoded: $0) })
  else { throw Failure("\(path) is not a feed") }
  let signer = try keys.first { text in
    guard let raw = Data(base64Encoded: text) else { throw Failure("\(text) is not base64") }
    return try Curve25519.Signing.PublicKey(rawRepresentation: raw)
      .isValidSignature(signature, for: payload)
  }
  guard let signer else { throw Failure("none of the given keys signed \(path)") }
  print("signed by \(signer)")
  print(String(decoding: payload, as: UTF8.self))
}

// MARK: Command line

/// `--name value` pairs; a name given twice keeps both values.
func parseOptions(_ arguments: [String]) throws -> [String: [String]] {
  var options: [String: [String]] = [:]
  var index = 0
  while index < arguments.count {
    let name = arguments[index]
    guard name.hasPrefix("--"), index + 1 < arguments.count else {
      throw Failure("expected --name value, found \(name)")
    }
    options[String(name.dropFirst(2)), default: []].append(arguments[index + 1])
    index += 2
  }
  return options
}

func run(_ arguments: [String]) throws {
  guard let command = arguments.first else { throw Failure("no command; see the file's head") }
  let rest = Array(arguments.dropFirst())
  func name() throws -> String {
    guard rest.count == 1 else { throw Failure("\(command) takes one name") }
    return rest[0]
  }
  switch command {
  case "new-key":
    let key = Curve25519.Signing.PrivateKey()
    try keepInKeychain(key, name: try name())
    print(publicText(key))
  case "public-key":
    print(publicText(try keyFromKeychain(try name())))
  case "export-key":
    print(try keyFromKeychain(try name()).rawRepresentation.base64EncodedString())
  case "import-key":
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    let key = try key(fromBase64: text)
    try keepInKeychain(key, name: try name())
    print(publicText(key))
  case "delete-key":
    let status = SecItemDelete(keychainQuery(try name()) as CFDictionary)
    guard status == errSecSuccess else { throw Failure("nothing was removed: \(status)") }
  case "new-key-file":
    let key = Curve25519.Signing.PrivateKey()
    let path = try name()
    guard
      FileManager.default.createFile(
        atPath: path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
        attributes: [.posixPermissions: 0o600])
    else { throw Failure("cannot write \(path)") }
    print(publicText(key))
  case "make":
    try makeFeed(try parseOptions(rest))
  case "verify":
    try verifyFeed(try parseOptions(rest))
  default:
    throw Failure("unknown command \(command)")
  }
}

do {
  try run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("update-feed: \(error)\n".utf8))
  exit(1)
}
