import Foundation
import zlib

/// CRC-32 (IEEE 802.3, the one zip uses), streaming, by the system's zlib:
/// it runs on the processor's CRC instructions. A table loop in Swift made
/// the checksum most of the time of opening a large file inside an archive.
struct CRC32 {
  /// zlib's running value; 0 starts a checksum.
  private var state: uLong = 0

  /// zlib takes the length of one call as a 32-bit number.
  private static let maxBytesPerCall = Int(uInt.max)

  init() {}

  mutating func update(_ data: Data) {
    data.withUnsafeBytes { bytes in update(bytes) }
  }

  mutating func update(_ bytes: UnsafeRawBufferPointer) {
    guard var address = bytes.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
    var remaining = bytes.count
    while remaining > 0 {
      let length = min(remaining, Self.maxBytesPerCall)
      state = crc32(state, address, uInt(length))
      address += length
      remaining -= length
    }
  }

  var value: UInt32 { UInt32(truncatingIfNeeded: state) }

  static func checksum(_ data: Data) -> UInt32 {
    var crc = CRC32()
    crc.update(data)
    return crc.value
  }
}
