import Foundation

/// A zip file as its directory describes it, with every record's bytes kept:
/// what `ZipUpdater` needs to write the archive again without decoding and
/// encoding anything it does not change. Stricter than `ZipReader`: a file
/// whose parts are not exactly where the end record says is refused, as
/// its other parts could not be carried over with certainty.
struct ZipLayout {
  /// One central directory record.
  struct Record {
    /// The fixed 46 bytes, signature included.
    var header: Data
    var name: Data
    var extra: Data
    var comment: Data
    var flags: UInt16
    var method: UInt16
    var compressedSize: UInt64
    var size: UInt64
    var localOffset: UInt64
    /// The offset is kept in the ZIP64 field, not in the header.
    var offsetIsWide: Bool
  }

  /// The ZIP64 end record's two version fields, when the file has one.
  struct WideEnd {
    let versionMadeBy: UInt16
    let versionNeeded: UInt16
  }

  let records: [Record]
  let directoryOffset: UInt64
  let wideEnd: WideEnd?
  let comment: Data

  enum Field {
    static let versionNeeded = 6
    static let flags = 8
    static let method = 10
    static let time = 12
    static let date = 14
    static let crc = 16
    static let compressedSize = 20
    static let size = 24
    static let extraLength = 30
    static let localOffset = 42
    static let headerSize = 46
    static let endRecordSize: UInt64 = 22
    static let wideLocatorSize: UInt64 = 20
    static let wideEndSize: UInt64 = 56
    /// A 32-bit field with this value has its real value in the ZIP64 field.
    static let wide32: UInt32 = 0xFFFF_FFFF
    static let wide16: UInt16 = 0xFFFF
    static let zip64ExtraID: UInt16 = 0x0001
    static let versionForZip64: UInt16 = 45
  }

  private struct End {
    var entryCount: UInt64
    var directorySize: UInt64
    var directoryOffset: UInt64
    var directoryEnd: UInt64
    var wideEnd: WideEnd?
    var comment: Data
  }

  static func read(_ handle: FileHandle, fileSize: UInt64) throws -> ZipLayout {
    let end = try readEnd(handle, fileSize: fileSize)
    guard end.directorySize <= ZipReader.maxCentralDirectorySize,
      end.entryCount <= UInt64(ZipReader.maxEntries)
    else { throw ArchiveUpdateError.unsupported("directory too large") }
    // Past 4 GB without ZIP64, or with data before the archive that the
    // offsets do not count, the directory is not where the end record says.
    guard end.directoryOffset <= end.directoryEnd,
      end.directoryEnd - end.directoryOffset == end.directorySize
    else { throw ArchiveUpdateError.unsupported("directory not where the end record says") }
    try handle.seek(toOffset: end.directoryOffset)
    guard let data = try handle.read(upToCount: Int(end.directorySize)),
      UInt64(data.count) == end.directorySize
    else { throw ArchiveReadError.truncated }
    var cursor = ByteCursor(data)
    var records: [Record] = []
    for _ in 0..<end.entryCount { records.append(try readRecord(&cursor)) }
    guard cursor.remaining == 0 else {
      throw ArchiveUpdateError.unsupported("data after the directory")
    }
    return ZipLayout(
      records: records, directoryOffset: end.directoryOffset, wideEnd: end.wideEnd,
      comment: end.comment)
  }

  private static func readEnd(_ handle: FileHandle, fileSize: UInt64) throws -> End {
    let tailLength = min(fileSize, 65_557)
    try handle.seek(toOffset: fileSize - tailLength)
    guard let tail = try handle.read(upToCount: Int(tailLength)),
      UInt64(tail.count) == tailLength, tailLength >= Field.endRecordSize,
      let found = lastEndRecord(in: tail)
    else { throw ArchiveReadError.corrupt("no end of central directory") }
    var cursor = ByteCursor(tail, at: found + 4)
    let disk = try cursor.u16()
    let directoryDisk = try cursor.u16()
    _ = try cursor.u16()  // entries on this disk
    let count16 = try cursor.u16()
    let size32 = try cursor.u32()
    let offset32 = try cursor.u32()
    let commentLength = Int(try cursor.u16())
    guard disk == 0, directoryDisk == 0 else {
      throw ArchiveUpdateError.unsupported("archive in several parts")
    }
    guard cursor.remaining == commentLength else {
      throw ArchiveUpdateError.unsupported("data after the end record")
    }
    let endAt = fileSize - tailLength + UInt64(found)
    var end = End(
      entryCount: UInt64(count16), directorySize: UInt64(size32),
      directoryOffset: UInt64(offset32), directoryEnd: endAt, wideEnd: nil,
      comment: try cursor.bytes(commentLength))
    // A count at its limit is no sign of ZIP64: an archive may hold exactly
    // 65 535 entries, and reading the directory proves the number.
    guard hasWideLocator(before: found, in: tail) else {
      guard size32 != Field.wide32, offset32 != Field.wide32 else {
        throw ArchiveUpdateError.unsupported("ZIP64 locator missing")
      }
      return end
    }
    try readWideEnd(handle, tail: tail, endRecordIndex: found, endAt: endAt, into: &end)
    return end
  }

  private static func hasWideLocator(before index: Int, in tail: Data) -> Bool {
    let length = Int(Field.wideLocatorSize)
    guard index >= length else { return false }
    var cursor = ByteCursor(tail, at: index - length)
    return (try? cursor.u32()) == ZipReader.Signature.zip64Locator
  }

  /// The ZIP64 record must end exactly where its locator begins: a longer
  /// record carries data this writer would not carry over.
  private static func readWideEnd(
    _ handle: FileHandle, tail: Data, endRecordIndex: Int, endAt: UInt64, into end: inout End
  ) throws {
    var locator = ByteCursor(tail, at: endRecordIndex - Int(Field.wideLocatorSize) + 4)
    let disk = try locator.u32()
    let wideAt = try locator.u64()
    let locatorAt = endAt - Field.wideLocatorSize
    guard disk == 0, wideAt <= locatorAt, locatorAt - wideAt == Field.wideEndSize else {
      throw ArchiveUpdateError.unsupported("extended ZIP64 end record")
    }
    try handle.seek(toOffset: wideAt)
    guard let record = try handle.read(upToCount: Int(Field.wideEndSize)),
      UInt64(record.count) == Field.wideEndSize
    else { throw ArchiveReadError.truncated }
    var cursor = ByteCursor(record)
    guard try cursor.u32() == ZipReader.Signature.zip64EndOfCentralDirectory else {
      throw ArchiveReadError.corrupt("bad ZIP64 record")
    }
    _ = try cursor.u64()  // record size
    let madeBy = try cursor.u16()
    let needed = try cursor.u16()
    guard try cursor.u32() == 0, try cursor.u32() == 0 else {
      throw ArchiveUpdateError.unsupported("archive in several parts")
    }
    _ = try cursor.u64()  // entries on this disk
    end.entryCount = try cursor.u64()
    end.directorySize = try cursor.u64()
    end.directoryOffset = try cursor.u64()
    end.directoryEnd = wideAt
    end.wideEnd = WideEnd(versionMadeBy: madeBy, versionNeeded: needed)
  }

  private static func lastEndRecord(in tail: Data) -> Int? {
    let bytes = [UInt8](tail)
    var index = bytes.count - Int(Field.endRecordSize)
    while index >= 0 {
      if bytes[index] == 0x50, bytes[index + 1] == 0x4B, bytes[index + 2] == 0x05,
        bytes[index + 3] == 0x06
      {
        return index
      }
      index -= 1
    }
    return nil
  }

  /// Every record of `directory`, however many the end record says there
  /// are: a count past 65 535 wraps without ZIP64.
  static func records(in directory: Data) throws -> [Record] {
    var cursor = ByteCursor(directory)
    var records: [Record] = []
    while cursor.remaining > 0 { records.append(try readRecord(&cursor)) }
    return records
  }

  private static func readRecord(_ cursor: inout ByteCursor) throws -> Record {
    let header = try cursor.bytes(Field.headerSize)
    var fixed = ByteCursor(header)
    guard try fixed.u32() == ZipReader.Signature.centralFileHeader else {
      throw ArchiveReadError.corrupt("bad central header")
    }
    _ = try fixed.u16()  // made by
    _ = try fixed.u16()  // needed
    let flags = try fixed.u16()
    let method = try fixed.u16()
    _ = try fixed.bytes(8)  // time, date, CRC
    let compressed32 = try fixed.u32()
    let size32 = try fixed.u32()
    let nameLength = Int(try fixed.u16())
    let extraLength = Int(try fixed.u16())
    let commentLength = Int(try fixed.u16())
    _ = try fixed.bytes(8)  // disk, attributes
    let offset32 = try fixed.u32()
    var record = Record(
      header: header, name: try cursor.bytes(nameLength), extra: try cursor.bytes(extraLength),
      comment: try cursor.bytes(commentLength), flags: flags, method: method,
      compressedSize: UInt64(compressed32), size: UInt64(size32),
      localOffset: UInt64(offset32), offsetIsWide: offset32 == Field.wide32)
    try applyWideValues(to: &record, size32: size32, compressed32: compressed32)
    return record
  }

  /// The ZIP64 field holds only the values whose 32-bit field is all ones,
  /// in this order: size, compressed size, offset.
  private static func applyWideValues(
    to record: inout Record, size32: UInt32, compressed32: UInt32
  ) throws {
    let needsWide =
      size32 == Field.wide32 || compressed32 == Field.wide32 || record.offsetIsWide
    guard needsWide else { return }
    guard let wide = ZipExtra(record.extra).first(Field.zip64ExtraID) else {
      throw ArchiveUpdateError.unsupported("ZIP64 field missing")
    }
    var cursor = ByteCursor(wide)
    if size32 == Field.wide32 { record.size = try cursor.u64() }
    if compressed32 == Field.wide32 { record.compressedSize = try cursor.u64() }
    if record.offsetIsWide { record.localOffset = try cursor.u64() }
  }
}

/// The extra fields of one zip header: `(id, length, data)` records, and
/// whatever bytes follow the last whole one.
struct ZipExtra {
  struct Field: Equatable {
    var id: UInt16
    var data: Data
  }

  var fields: [Field] = []
  /// Bytes after the last whole field; kept so that a header is never
  /// shortened by reading it.
  var tail = Data()

  init(_ data: Data) {
    var cursor = ByteCursor(data)
    while cursor.remaining >= 4 {
      var probe = cursor
      guard let id = try? probe.u16(), let length = try? probe.u16(),
        probe.remaining >= Int(length), let body = try? probe.bytes(Int(length))
      else { break }
      fields.append(Field(id: id, data: body))
      cursor = probe
    }
    tail = (try? cursor.bytes(cursor.remaining)) ?? Data()
  }

  init(fields: [Field]) { self.fields = fields }

  func first(_ id: UInt16) -> Data? { fields.first { $0.id == id }?.data }

  /// Nil when a field or the whole does not fit the 16-bit lengths.
  var serialized: Data? {
    var out = Data()
    for field in fields {
      guard let length = UInt16(exactly: field.data.count) else { return nil }
      out.appendLE(field.id)
      out.appendLE(length)
      out.append(field.data)
    }
    out.append(tail)
    return out.count <= Int(UInt16.max) ? out : nil
  }
}

extension Data {
  mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
    Swift.withUnsafeBytes(of: value.littleEndian) { bytes in append(contentsOf: bytes) }
  }

  /// Overwrites the bytes at `offset` (from the start of this value).
  mutating func putLE<T: FixedWidthInteger>(_ value: T, at offset: Int) {
    let start = startIndex + offset
    Swift.withUnsafeBytes(of: value.littleEndian) { bytes in
      replaceSubrange(start..<(start + bytes.count), with: bytes)
    }
  }
}
