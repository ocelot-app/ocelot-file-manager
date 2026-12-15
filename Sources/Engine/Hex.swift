import Foundation

/// Bytes as lowercase hex: digests in cache keys, signatures, temp names.
enum Hex {
  private static let digits = Array("0123456789abcdef".utf8)

  /// Lowercase hex without a formatter per byte (a scan hashes every candidate).
  static func lowercase(_ bytes: [UInt8]) -> String {
    var characters = [UInt8]()
    characters.reserveCapacity(bytes.count * 2)
    for byte in bytes {
      characters.append(digits[Int(byte >> 4)])
      characters.append(digits[Int(byte & 0x0F)])
    }
    return String(decoding: characters, as: UTF8.self)
  }
}
