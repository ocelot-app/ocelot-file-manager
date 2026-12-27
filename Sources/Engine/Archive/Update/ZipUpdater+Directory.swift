import Foundation

/// The end of the new zip file: the directory with every record's new
/// offset, then the end records. A record of an entry that did not change
/// keeps all its bytes but the offset.
extension ZipUpdater {
  func writeDirectory(
    of layout: ZipLayout, target: Int, entry: NewEntry, regions: [Region], to output: inout Output
  ) throws {
    var offsets = [UInt64](repeating: 0, count: layout.records.count)
    for region in regions { offsets[region.index] = region.newOffset }
    let directoryAt = output.position
    for (index, record) in layout.records.enumerated() {
      let bytes =
        index == target
        ? try newRecord(record, entry: entry, offset: offsets[index])
        : try movedRecord(record, to: offsets[index])
      try output.write(bytes)
    }
    let directorySize = output.position - directoryAt
    let count = UInt64(layout.records.count)
    let needsWide =
      layout.wideEnd != nil || count >= UInt64(ZipLayout.Field.wide16) || directorySize >= wideFrom
      || directoryAt >= wideFrom
    if needsWide {
      try output.write(
        Self.wideEnd(
          layout.wideEnd, count: count, size: directorySize, offset: directoryAt,
          at: output.position))
    }
    var end = Data()
    end.appendLE(ZipReader.Signature.endOfCentralDirectory)
    end.appendLE(UInt16(0))
    end.appendLE(UInt16(0))
    let count16 = count >= UInt64(ZipLayout.Field.wide16) ? ZipLayout.Field.wide16 : UInt16(count)
    end.appendLE(count16)
    end.appendLE(count16)
    end.appendLE(narrow(directorySize))
    end.appendLE(narrow(directoryAt))
    end.appendLE(UInt16(layout.comment.count))
    try output.write(end + layout.comment)
  }

  /// The 32-bit field for `value`: all ones when it goes into a ZIP64 field.
  private func narrow(_ value: UInt64) -> UInt32 {
    value >= wideFrom ? ZipLayout.Field.wide32 : UInt32(truncatingIfNeeded: value)
  }

  /// The ZIP64 end record and its locator, which says where the record is.
  private static func wideEnd(
    _ old: ZipLayout.WideEnd?, count: UInt64, size: UInt64, offset: UInt64, at position: UInt64
  ) -> Data {
    let version = ZipLayout.Field.versionForZip64
    var record = Data()
    record.appendLE(ZipReader.Signature.zip64EndOfCentralDirectory)
    record.appendLE(UInt64(ZipLayout.Field.wideEndSize - 12))  // what follows this field
    record.appendLE(old?.versionMadeBy ?? version)
    record.appendLE(old?.versionNeeded ?? version)
    record.appendLE(UInt32(0))
    record.appendLE(UInt32(0))
    record.appendLE(count)
    record.appendLE(count)
    record.appendLE(size)
    record.appendLE(offset)
    record.appendLE(ZipReader.Signature.zip64Locator)
    record.appendLE(UInt32(0))
    record.appendLE(position)
    record.appendLE(UInt32(1))  // one disk
    return record
  }

  /// A record whose entry only moved. While the offset fits the field it
  /// had, the field alone changes; when it must go into a ZIP64 field, that
  /// field is added or extended and nothing else is touched.
  private func movedRecord(_ record: ZipLayout.Record, to offset: UInt64) throws -> Data {
    var header = record.header
    if !record.offsetIsWide, offset < wideFrom {
      header.putLE(UInt32(truncatingIfNeeded: offset), at: ZipLayout.Field.localOffset)
      return header + record.name + record.extra + record.comment
    }
    let sizeIsWide = Self.field32(header, ZipLayout.Field.size) == ZipLayout.Field.wide32
    let compressedIsWide =
      Self.field32(header, ZipLayout.Field.compressedSize) == ZipLayout.Field.wide32
    var extra = ZipExtra(record.extra)
    let position = extra.fields.firstIndex { $0.id == ZipLayout.Field.zip64ExtraID }
    let before = position.map { extra.fields[$0].data } ?? Data()
    // The values before the offset, then the offset, then what came after it.
    let leading = (sizeIsWide ? 8 : 0) + (compressedIsWide ? 8 : 0)
    guard before.count >= leading else {
      throw ArchiveUpdateError.unsupported("ZIP64 field too short")
    }
    var wide = Data(before.prefix(leading))
    wide.appendLE(offset)
    wide.append(before.dropFirst(leading + (record.offsetIsWide ? 8 : 0)))
    if let position {
      extra.fields[position].data = wide
    } else {
      extra.fields.insert(.init(id: ZipLayout.Field.zip64ExtraID, data: wide), at: 0)
    }
    return try Self.assembled(header, record: record, extra: extra, offsetIsWide: true, offset: 0)
  }

  /// The record of the replaced entry: the old one's host, attributes, name
  /// and comment, with the new entry's numbers.
  private func newRecord(_ record: ZipLayout.Record, entry: NewEntry, offset: UInt64) throws
    -> Data
  {
    var header = record.header
    header.putLE(record.flags & Flag.utf8Name, at: ZipLayout.Field.flags)
    header.putLE(entry.dosTime, at: ZipLayout.Field.time)
    header.putLE(entry.dosDate, at: ZipLayout.Field.date)
    header.putLE(entry.crc, at: ZipLayout.Field.crc)
    var wide = Data()
    let sizeIsWide = entry.size >= wideFrom
    let compressedIsWide = entry.compressedSize >= wideFrom
    let offsetIsWide = offset >= wideFrom
    if sizeIsWide { wide.appendLE(entry.size) }
    if compressedIsWide { wide.appendLE(entry.compressedSize) }
    if offsetIsWide { wide.appendLE(offset) }
    header.putLE(narrow(entry.size), at: ZipLayout.Field.size)
    header.putLE(narrow(entry.compressedSize), at: ZipLayout.Field.compressedSize)
    var extra = ZipExtra(fields: Self.carried(ZipExtra(record.extra).fields, time: entry.unixTime))
    if !wide.isEmpty {
      extra.fields.insert(.init(id: ZipLayout.Field.zip64ExtraID, data: wide), at: 0)
    }
    let needed = wide.isEmpty ? entry.versionNeeded : ZipLayout.Field.versionForZip64
    header.putLE(needed, at: ZipLayout.Field.versionNeeded)
    return try Self.assembled(
      header, record: record, extra: extra, offsetIsWide: offsetIsWide, offset: offset)
  }

  private static func assembled(
    _ header: Data, record: ZipLayout.Record, extra: ZipExtra, offsetIsWide: Bool, offset: UInt64
  ) throws -> Data {
    guard let extraBytes = extra.serialized else {
      throw ArchiveUpdateError.unsupported("extra fields too long")
    }
    var header = header
    header.putLE(UInt16(extraBytes.count), at: ZipLayout.Field.extraLength)
    let offset32 = offsetIsWide ? ZipLayout.Field.wide32 : UInt32(truncatingIfNeeded: offset)
    header.putLE(offset32, at: ZipLayout.Field.localOffset)
    if offsetIsWide {
      let needed = max(
        field16(header, ZipLayout.Field.versionNeeded), ZipLayout.Field.versionForZip64)
      header.putLE(needed, at: ZipLayout.Field.versionNeeded)
    }
    return header + record.name + extraBytes + record.comment
  }

  private static func field32(_ header: Data, _ offset: Int) -> UInt32 {
    var cursor = ByteCursor(header, at: offset)
    return (try? cursor.u32()) ?? 0
  }

  private static func field16(_ header: Data, _ offset: Int) -> UInt16 {
    var cursor = ByteCursor(header, at: offset)
    return (try? cursor.u16()) ?? 0
  }
}
