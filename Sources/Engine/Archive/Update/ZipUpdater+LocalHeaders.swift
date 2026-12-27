import Foundation

/// The local records of the old file, looked at before anything is written.
/// The writer cuts the file where one record ends and the next begins; an
/// archive whose records overlap would be cut through another entry's data.
extension ZipUpdater {
  /// What stands before one entry's data.
  private struct LocalHeader {
    let name: Data
    let extra: Data
    let length: UInt64
  }

  /// Every record must lie whole in its region, and the region of the entry
  /// to replace must hold nothing but that entry: the rest would go with the
  /// old data. Returns the extra fields of its local header.
  static func checkedExtra(
    of target: Int, in layout: ZipLayout, regions: [Range<UInt64>], source: FileHandle
  ) throws -> Data {
    var extra = Data()
    for (index, record) in layout.records.enumerated() {
      try Task.checkCancellation()
      let region = regions[index]
      let header = try localHeader(in: source, at: region.lowerBound)
      guard record.compressedSize <= region.byteCount,
        header.length <= region.byteCount - record.compressedSize
      else { throw ArchiveUpdateError.unsupported("entries overlap") }
      guard index == target else { continue }
      guard header.name == record.name else {
        throw ArchiveReadError.corrupt("local header names another entry")
      }
      extra = header.extra
      let rest = (region.lowerBound + header.length + record.compressedSize)..<region.upperBound
      try checkNothingElse(in: rest, after: record, source: source)
    }
    return extra
  }

  private static func localHeader(in source: FileHandle, at offset: UInt64) throws -> LocalHeader {
    let fixedSize = Int(ZipReader.localHeaderSize)
    try source.seek(toOffset: offset)
    guard let fixed = try source.readPiece(fixedSize), fixed.count == fixedSize else {
      throw ArchiveReadError.truncated
    }
    var cursor = ByteCursor(fixed)
    guard try cursor.u32() == ZipReader.Signature.localFileHeader else {
      throw ArchiveReadError.corrupt("bad local header")
    }
    _ = try cursor.bytes(22)
    let nameLength = Int(try cursor.u16())
    let extraLength = Int(try cursor.u16())
    let rest = try source.readPiece(nameLength + extraLength) ?? Data()
    guard rest.count == nameLength + extraLength else { throw ArchiveReadError.truncated }
    return LocalHeader(
      name: Data(rest.prefix(nameLength)), extra: Data(rest.suffix(extraLength)),
      length: UInt64(fixedSize + nameLength + extraLength))
  }

  /// After the data there may be the entry's own data descriptor and
  /// padding, not a signing block or an entry the directory does not list.
  private static func checkNothingElse(
    in rest: Range<UInt64>, after record: ZipLayout.Record, source: FileHandle
  ) throws {
    guard !rest.isEmpty else { return }
    let longest = min(rest.byteCount, DataDescriptor.longest)
    try source.seek(toOffset: rest.lowerBound)
    let head = try source.readPiece(Int(longest)) ?? Data()
    let descriptor = DataDescriptor.length(in: head, for: record)
    var reader = BoundedReader(
      handle: source, offset: rest.lowerBound + descriptor, length: rest.byteCount - descriptor)
    while let data = try reader.next(chunk) {
      try Task.checkCancellation()
      guard data.allSatisfy({ $0 == 0 }) else {
        throw ArchiveUpdateError.unsupported("data between entries")
      }
    }
  }
}

/// The CRC and sizes written after an entry's data: with or without a
/// signature, with 32-bit or 64-bit sizes, and no mark of which it is.
private enum DataDescriptor {
  static let longest: UInt64 = 24
  private static let signature: UInt32 = 0x0807_4B50

  /// The length of the form whose numbers are `record`'s; 0 when none is.
  static func length(in data: Data, for record: ZipLayout.Record) -> UInt64 {
    var header = ByteCursor(record.header, at: ZipLayout.Field.crc)
    guard let crc = try? header.u32() else { return 0 }
    for isWide in [true, false] {
      for isSigned in [true, false] {
        var expected = Data()
        if isSigned { expected.appendLE(signature) }
        expected.appendLE(crc)
        if isWide {
          expected.appendLE(record.compressedSize)
          expected.appendLE(record.size)
        } else {
          expected.appendLE(UInt32(truncatingIfNeeded: record.compressedSize))
          expected.appendLE(UInt32(truncatingIfNeeded: record.size))
        }
        if data.starts(with: expected) { return UInt64(expected.count) }
      }
    }
    return 0
  }
}
