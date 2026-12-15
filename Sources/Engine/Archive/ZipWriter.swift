import Foundation

/// Builds a small zip in memory with STORED (uncompressed) entries: enough
/// for the Office Open XML files New Document creates, readable
/// by every zip reader including ours. Not for user data — Compress uses ditto.
enum ZipWriter {
  struct Entry {
    let path: String
    let data: Data
  }

  enum WriteError: Error, Equatable {
    /// An entry or the whole archive does not fit the 32-bit zip fields (no ZIP64 here).
    case tooLarge
    case badPath(String)
  }

  /// 1980-01-01 00:00 in DOS format: a fixed date keeps the output reproducible.
  private static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1
  private static let dosTime: UInt16 = 0
  /// Bit 11: names are UTF-8.
  private static let utf8Flag: UInt16 = 1 << 11
  private static let versionNeeded: UInt16 = 20

  static func archive(_ entries: [Entry]) throws -> Data {
    var output = Data()
    var central = Data()
    for entry in entries {
      let components = entry.path.split(separator: "/", omittingEmptySubsequences: false)
      guard !entry.path.isEmpty, !entry.path.hasPrefix("/"), !components.contains("..") else {
        throw WriteError.badPath(entry.path)
      }
      let name = Data(entry.path.utf8)
      guard let size = UInt32(exactly: entry.data.count),
        let offset = UInt32(exactly: output.count),
        let nameLength = UInt16(exactly: name.count)
      else { throw WriteError.tooLarge }
      let crc = CRC32.checksum(entry.data)
      output.append(localHeader(name: name, nameLength: nameLength, crc: crc, size: size))
      output.append(name)
      output.append(entry.data)
      central.append(
        centralHeader(name: name, nameLength: nameLength, crc: crc, size: size, offset: offset))
    }
    guard let centralOffset = UInt32(exactly: output.count),
      let centralSize = UInt32(exactly: central.count),
      let count = UInt16(exactly: entries.count)
    else { throw WriteError.tooLarge }
    output.append(central)
    output.append(endOfCentralDirectory(count: count, size: centralSize, offset: centralOffset))
    return output
  }

  private static func localHeader(name: Data, nameLength: UInt16, crc: UInt32, size: UInt32) -> Data
  {
    var header = Data()
    header.appendLittleEndian(UInt32(0x0403_4B50))
    header.appendLittleEndian(versionNeeded)
    header.appendLittleEndian(utf8Flag)
    header.appendLittleEndian(UInt16(0))  // stored
    header.appendLittleEndian(dosTime)
    header.appendLittleEndian(dosDate)
    header.appendLittleEndian(crc)
    header.appendLittleEndian(size)  // compressed = uncompressed when stored
    header.appendLittleEndian(size)
    header.appendLittleEndian(nameLength)
    header.appendLittleEndian(UInt16(0))  // no extra field
    return header
  }

  private static func centralHeader(
    name: Data, nameLength: UInt16, crc: UInt32, size: UInt32, offset: UInt32
  ) -> Data {
    var header = Data()
    header.appendLittleEndian(UInt32(0x0201_4B50))
    header.appendLittleEndian(versionNeeded)  // made by
    header.appendLittleEndian(versionNeeded)
    header.appendLittleEndian(utf8Flag)
    header.appendLittleEndian(UInt16(0))
    header.appendLittleEndian(dosTime)
    header.appendLittleEndian(dosDate)
    header.appendLittleEndian(crc)
    header.appendLittleEndian(size)
    header.appendLittleEndian(size)
    header.appendLittleEndian(nameLength)
    header.appendLittleEndian(UInt16(0))  // extra
    header.appendLittleEndian(UInt16(0))  // comment
    header.appendLittleEndian(UInt16(0))  // disk
    header.appendLittleEndian(UInt16(0))  // internal attributes
    header.appendLittleEndian(UInt32(0))  // external attributes
    header.appendLittleEndian(offset)
    header.append(name)
    return header
  }

  private static func endOfCentralDirectory(count: UInt16, size: UInt32, offset: UInt32) -> Data {
    var record = Data()
    record.appendLittleEndian(UInt32(0x0605_4B50))
    record.appendLittleEndian(UInt16(0))
    record.appendLittleEndian(UInt16(0))
    record.appendLittleEndian(count)
    record.appendLittleEndian(count)
    record.appendLittleEndian(size)
    record.appendLittleEndian(offset)
    record.appendLittleEndian(UInt16(0))  // comment length
    return record
  }
}

extension Data {
  fileprivate mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
    Swift.withUnsafeBytes(of: value.littleEndian) { bytes in append(contentsOf: bytes) }
  }
}
