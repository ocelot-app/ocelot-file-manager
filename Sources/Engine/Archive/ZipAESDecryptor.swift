import CommonCrypto
import Foundation

/// WinZip AES ("AE-1"/"AE-2", method 99): salt + 2-byte password verifier,
/// AES-CTR with a LITTLE-endian counter starting at 1, HMAC-SHA1 over the
/// ciphertext whose first 10 bytes are the authentication code. Keys come from
/// PBKDF2-HMAC-SHA1 with 1 000 iterations. CommonCrypto only does big-endian
/// CTR, so the keystream is produced block by block through AES-ECB.
final class ZipAESDecryptor: Decryptor {
  let verifiesCRC = false
  private let key: Data
  private var counter: UInt64 = 1
  private var keystream = Data()
  private var hmac = CCHmacContext()
  private let totalCiphertext: UInt64
  private var consumed: UInt64 = 0
  private var pendingTail = Data()

  /// Nil when the entry is not AES-encrypted. Otherwise consumes salt and
  /// verifier from `input` and throws `wrongPassword` when they disagree.
  static func forAESEntry(entry: ArchiveEntry, password: String, input: inout BoundedReader) throws
    -> ZipAESDecryptor?
  {
    guard case .zip(_, _, _, _, let compressedSize, _) = entry.locator,
      let strength = try aesStrength(entry: entry)
    else {
      return nil
    }
    let saltLength = strength.saltLength
    // Salt, 2-byte verifier and the 10-byte authentication code are the fixed
    // overhead; a smaller entry cannot hold them.
    guard compressedSize >= UInt64(saltLength + 2 + 10) else { throw ArchiveReadError.truncated }
    let header = try input.next(saltLength + 2) ?? Data()
    guard header.count == saltLength + 2 else { throw ArchiveReadError.truncated }
    let salt = header.prefix(saltLength)
    let verifier = header.suffix(2)
    let derived = try pbkdf2(password: password, salt: salt, length: strength.keyLength * 2 + 2)
    guard derived.suffix(2) == verifier else { throw ArchiveReadError.wrongPassword }
    let ciphertextLength = compressedSize - UInt64(saltLength + 2) - 10
    return ZipAESDecryptor(
      key: derived.prefix(strength.keyLength),
      macKey: derived.dropFirst(strength.keyLength).prefix(strength.keyLength),
      ciphertextLength: ciphertextLength)
  }

  private init(key: Data, macKey: Data, ciphertextLength: UInt64) {
    self.key = Data(key)
    self.totalCiphertext = ciphertextLength
    let mac = Data(macKey)
    mac.withUnsafeBytes {
      CCHmacInit(&hmac, CCHmacAlgorithm(kCCHmacAlgSHA1), $0.baseAddress, mac.count)
    }
  }

  /// The last 10 bytes of the range are the auth code, not ciphertext: they are
  /// held back until the stream ends.
  func decrypt(_ data: Data) throws -> Data {
    var buffer = pendingTail + data
    let cipherLeft = totalCiphertext - consumed
    let take = Int(min(UInt64(max(buffer.count - 10, 0)), cipherLeft))
    let cipher = buffer.prefix(take)
    buffer.removeFirst(take)
    pendingTail = buffer
    consumed += UInt64(take)
    guard !cipher.isEmpty else { return Data() }
    cipher.withUnsafeBytes { CCHmacUpdate(&hmac, $0.baseAddress, cipher.count) }
    return try xorKeystream(Data(cipher))
  }

  func finishAndAuthenticate() throws -> Bool {
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
    CCHmacFinal(&hmac, &digest)
    guard pendingTail.count == 10 else { throw ArchiveReadError.truncated }
    return Data(digest.prefix(10)) == pendingTail
  }

  private func xorKeystream(_ cipher: Data) throws -> Data {
    var out = Data(capacity: cipher.count)
    var index = 0
    while index < cipher.count {
      if keystream.isEmpty {
        keystream = try Self.keystreamBlock(key: key, counter: counter)
        counter += 1
      }
      let take = min(keystream.count, cipher.count - index)
      for offset in 0..<take {
        out.append(
          cipher[cipher.startIndex + index + offset] ^ keystream[keystream.startIndex + offset])
      }
      keystream.removeFirst(take)
      index += take
    }
    return out
  }

  /// The authentication code covers the encrypted bytes only: a block that
  /// could not be made must stop the extraction, or the file is garbage
  /// that passed the check.
  static func keystreamBlock(key: Data, counter: UInt64) throws -> Data {
    var block = [UInt8](repeating: 0, count: 16)
    var value = counter
    for position in 0..<8 {
      block[position] = UInt8(value & 0xFF)
      value >>= 8
    }  // little-endian counter
    var out = [UInt8](repeating: 0, count: 16)
    var moved = 0
    let status = key.withUnsafeBytes { keyBytes in
      CCCrypt(
        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
        keyBytes.baseAddress, key.count, nil, block, 16, &out, 16, &moved)
    }
    guard status == kCCSuccess, moved == out.count else {
      throw ArchiveReadError.integrity("decryption failed")
    }
    return Data(out)
  }

  // MARK: Parameters

  private struct Strength {
    let keyLength: Int
    var saltLength: Int { keyLength / 2 }
  }

  /// Strength byte from the 0x9901 extra field; nil when the entry is not AES.
  private static func aesStrength(entry: ArchiveEntry) throws -> Strength? {
    guard let strength = entry.aesStrength else { return nil }
    switch strength {
    case 1: return Strength(keyLength: 16)
    case 2: return Strength(keyLength: 24)
    case 3: return Strength(keyLength: 32)
    default: throw ArchiveReadError.unsupportedEntry("AES strength \(strength)")
    }
  }

  private static func pbkdf2(password: String, salt: Data, length: Int) throws -> Data {
    var derived = [UInt8](repeating: 0, count: length)
    let passwordBytes = Array(password.utf8)
    let status = salt.withUnsafeBytes { saltBytes in
      CCKeyDerivationPBKDF(
        CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.map { CChar(bitPattern: $0) },
        passwordBytes.count,
        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1_000, &derived, length)
    }
    guard status == kCCSuccess else { throw ArchiveReadError.integrity("key derivation failed") }
    return Data(derived)
  }
}
