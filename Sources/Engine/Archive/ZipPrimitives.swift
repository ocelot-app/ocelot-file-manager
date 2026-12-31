import Compression
import Foundation

// MARK: - Helpers

/// Little-endian reads over a Data slice with bounds checks (every read can throw).
struct ByteCursor {
  private let data: Data
  private var index: Int

  init(_ data: Data, at offset: Int = 0) {
    self.data = data
    self.index = data.startIndex + offset
  }

  var remaining: Int { data.endIndex - index }

  mutating func u8() throws -> UInt8 {
    guard remaining >= 1 else { throw ArchiveReadError.truncated }
    defer { index += 1 }
    return data[index]
  }

  mutating func u16() throws -> UInt16 {
    UInt16(try u8()) | UInt16(try u8()) << 8
  }

  mutating func u32() throws -> UInt32 {
    UInt32(try u16()) | UInt32(try u16()) << 16
  }

  mutating func u64() throws -> UInt64 {
    UInt64(try u32()) | UInt64(try u32()) << 32
  }

  mutating func bytes(_ count: Int) throws -> Data {
    guard count >= 0, remaining >= count else { throw ArchiveReadError.truncated }
    defer { index += count }
    return data.subdata(in: index..<(index + count))
  }
}

extension FileHandle {
  /// The next bytes; nil at the end of the file. For loops over a whole
  /// file: `read` leaves its buffers to the autorelease pool, and a
  /// synchronous loop never gets to empty that, so the memory in use would
  /// grow with the file.
  func readPiece(_ count: Int) throws -> Data? {
    let data = try autoreleasepool { try read(upToCount: count) }
    return data?.isEmpty == false ? data : nil
  }
}

/// Reads a byte range of a file in chunks; `next()` returns nil at the end of the range.
struct BoundedReader {
  static let chunk = 64 * 1_024
  private let handle: FileHandle
  private var position: UInt64
  private let end: UInt64

  /// A range past `UInt64.max` is clamped: the reader then stops at the file's
  /// end like any other short range, instead of trapping on a header's number.
  init(handle: FileHandle, offset: UInt64, length: UInt64) {
    self.handle = handle
    self.position = offset
    let (end, overflowed) = offset.addingReportingOverflow(length)
    self.end = overflowed ? UInt64.max : end
  }

  var remaining: UInt64 { end - position }

  mutating func next(_ maximum: Int = BoundedReader.chunk) throws -> Data? {
    guard position < end else { return nil }
    let count = Int(min(UInt64(maximum), end - position))
    try handle.seek(toOffset: position)
    guard let data = try handle.readPiece(count) else {
      throw ArchiveReadError.truncated
    }
    position += UInt64(data.count)
    return data
  }
}

protocol Decryptor {
  mutating func decrypt(_ data: Data) throws -> Data
  /// Called after the last chunk; false means authentication failed.
  func finishAndAuthenticate() throws -> Bool
  /// ZipCrypto entries still carry a CRC; AES entries are authenticated instead.
  var verifiesCRC: Bool { get }
}

/// PKWARE traditional encryption (weak, but still common). Keys per APPNOTE 6.1.
struct ZipCryptoDecryptor: Decryptor {
  private var key0: UInt32 = 0x1234_5678
  private var key1: UInt32 = 0x2345_6789
  private var key2: UInt32 = 0x3456_7890
  let verifiesCRC = true

  init(password: String) {
    for byte in password.utf8 { update(byte) }
  }

  private mutating func update(_ byte: UInt8) {
    key0 = Self.crcStep(key0, byte)
    key1 = (key1 &+ (key0 & 0xFF)) &* 134_775_813 &+ 1
    key2 = Self.crcStep(key2, UInt8(key1 >> 24))
  }

  private static func crcStep(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
    var value = (crc ^ UInt32(byte)) & 0xFF
    for _ in 0..<8 { value = (value & 1) != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    return value ^ (crc >> 8)
  }

  mutating func decrypt(_ data: Data) -> Data {
    var out = Data(capacity: data.count)
    for byte in data {
      let temp = (key2 | 2) & 0xFFFF
      let keyByte = UInt8(((temp &* (temp ^ 1)) >> 8) & 0xFF)
      let plain = byte ^ keyByte
      update(plain)
      out.append(plain)
    }
    return out
  }

  func finishAndAuthenticate() throws -> Bool { true }
}
