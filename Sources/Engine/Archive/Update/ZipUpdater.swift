import Compression
import Foundation

/// Writes a zip archive again with one entry's content replaced. Every
/// other entry's local record (header, data, data descriptor) is copied as
/// bytes, in the same order; only the directory at the end is written anew,
/// as the offsets in it move. The new entry keeps its name's bytes, its
/// place, its compression method, its permissions and its comment.
struct ZipUpdater {
  /// Offsets and counts from this value up go into ZIP64 fields. The
  /// format's own limit; tests lower it to reach those fields with small files.
  var wideFrom: UInt64 = 0xFFFF_FFFF
  /// A new entry this large gets ZIP64 sizes in its local header, written
  /// before its compressed size is known: deflate can grow data by a few
  /// bytes per 64 KB, so the limit sits 16 MB below 4 GB.
  var wideEntryFrom: UInt64 = 0xFF00_0000

  static let chunk = 1 << 20

  /// Where each part of the new file is, for the check that follows.
  struct Outcome {
    let layout: ZipLayout
    /// Index in `layout.records` of the replaced entry.
    let target: Int
    /// Record index → where its local record starts in the old and the new
    /// file, and how long it is (the new length, for the target).
    let regions: [Region]
    let prefixLength: UInt64
  }

  struct Region {
    let index: Int
    let oldOffset: UInt64
    let newOffset: UInt64
    let length: UInt64
  }

  /// `entry` is the index's entry for the file to replace; `file` holds the
  /// new content and `modified` its date. `new` must not exist.
  func rewrite(
    _ old: URL, replacing entry: ArchiveEntry, with file: URL, modified: Date, to new: URL,
    progress: (Int64) -> Void
  ) throws -> Outcome {
    let source = try FileHandle(forReadingFrom: old)
    defer { try? source.close() }
    let fileSize = try source.seekToEnd()
    let layout = try ZipLayout.read(source, fileSize: fileSize)
    let target = try Self.target(for: entry, in: layout)
    let order = try Self.fileOrder(of: layout)
    let oldRegions = Self.oldRegions(of: layout, order: order)
    let local = try Self.localHeader(
      of: layout.records[target], in: source, region: oldRegions[target])

    guard FileManager.default.createFile(atPath: new.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: new.path])
    }
    var output = Output(handle: try FileHandle(forWritingTo: new))
    defer { try? output.handle.close() }
    let prefixLength = order.first.map { layout.records[$0].localOffset } ?? layout.directoryOffset
    try output.copy(from: source, at: 0, length: prefixLength, progress: progress)

    var regions: [Region] = []
    var written: NewEntry?
    for index in order {
      try Task.checkCancellation()
      let region = oldRegions[index]
      let start = output.position
      if index == target {
        written = try writeEntry(
          layout.records[index], localExtra: local.extra, from: file, modified: modified,
          to: &output, progress: progress)
      } else {
        try output.copy(
          from: source, at: region.lowerBound, length: region.byteCount, progress: progress)
      }
      regions.append(
        Region(
          index: index, oldOffset: region.lowerBound, newOffset: start,
          length: output.position - start))
    }
    guard let written else { throw ArchiveUpdateError.entryChanged }
    try writeDirectory(of: layout, target: target, entry: written, regions: regions, to: &output)
    try output.handle.synchronize()
    return Outcome(layout: layout, target: target, regions: regions, prefixLength: prefixLength)
  }

  // MARK: Reading the old file

  /// The record `entry` came from: at its offset, with its name, and the
  /// only one with that name.
  private static func target(for entry: ArchiveEntry, in layout: ZipLayout) throws -> Int {
    guard case .zip(let offset, _, _, _, _, _) = entry.locator else {
      throw ArchiveUpdateError.entryChanged
    }
    if layout.records.contains(where: { $0.flags & Flag.anyEncryption != 0 }) {
      throw ArchiveUpdateError.encrypted
    }
    var named: [Int] = []
    for (index, record) in layout.records.enumerated()
    where ArchiveIndex.normalize(ZipReader.decodeName(record.name)) == entry.path {
      named.append(index)
    }
    guard named.count <= 1 else { throw ArchiveUpdateError.duplicateName }
    guard let index = named.first, layout.records[index].localOffset == offset else {
      throw ArchiveUpdateError.entryChanged
    }
    let method = layout.records[index].method
    guard method == ZipReader.Method.stored.rawValue || method == ZipReader.Method.deflate.rawValue
    else { throw ArchiveUpdateError.unsupported("compression method \(method)") }
    return index
  }

  /// Record indexes in the order their local records lie in the file. Two
  /// records at one offset, or one past the directory, cannot be copied
  /// apart from each other.
  private static func fileOrder(of layout: ZipLayout) throws -> [Int] {
    let order = layout.records.indices.sorted {
      layout.records[$0].localOffset < layout.records[$1].localOffset
    }
    for (position, index) in order.enumerated() {
      let offset = layout.records[index].localOffset
      guard offset < layout.directoryOffset else { throw ArchiveReadError.truncated }
      if position > 0, layout.records[order[position - 1]].localOffset == offset {
        throw ArchiveUpdateError.unsupported("two entries at one offset")
      }
    }
    return order
  }

  /// Each record's bytes run to the next record in the file, or to the
  /// directory: a data descriptor after the data is inside.
  private static func oldRegions(of layout: ZipLayout, order: [Int]) -> [Range<UInt64>] {
    var regions = [Range<UInt64>](repeating: 0..<0, count: layout.records.count)
    for (position, index) in order.enumerated() {
      let start = layout.records[index].localOffset
      let end =
        position + 1 < order.count
        ? layout.records[order[position + 1]].localOffset : layout.directoryOffset
      regions[index] = start..<end
    }
    return regions
  }

  /// The local header of the entry to replace must be the directory's
  /// entry (same name bytes) and its data must fit before the next entry.
  private static func localHeader(
    of record: ZipLayout.Record, in source: FileHandle, region: Range<UInt64>
  ) throws -> (extra: Data, length: UInt64) {
    try source.seek(toOffset: region.lowerBound)
    let fixedSize = Int(ZipReader.localHeaderSize)
    guard let fixed = try source.read(upToCount: fixedSize), fixed.count == fixedSize else {
      throw ArchiveReadError.truncated
    }
    var cursor = ByteCursor(fixed)
    guard try cursor.u32() == ZipReader.Signature.localFileHeader else {
      throw ArchiveReadError.corrupt("bad local header")
    }
    _ = try cursor.bytes(22)
    let nameLength = Int(try cursor.u16())
    let extraLength = Int(try cursor.u16())
    guard let rest = try source.read(upToCount: nameLength + extraLength),
      rest.count == nameLength + extraLength
    else { throw ArchiveReadError.truncated }
    guard rest.prefix(nameLength) == record.name else {
      throw ArchiveReadError.corrupt("local header names another entry")
    }
    let length = UInt64(fixedSize + nameLength + extraLength)
    guard record.compressedSize <= region.byteCount,
      length <= region.byteCount - record.compressedSize
    else { throw ArchiveUpdateError.unsupported("entries overlap") }
    return (Data(rest.suffix(extraLength)), length)
  }

  // MARK: The new entry

  enum Flag {
    static let encrypted: UInt16 = 1 << 0
    static let strongEncryption: UInt16 = 1 << 6
    static let maskedHeaders: UInt16 = 1 << 13
    static let anyEncryption = encrypted | strongEncryption | maskedHeaders
    /// The one flag the new entry keeps: its name is UTF-8.
    static let utf8Name: UInt16 = 1 << 11
  }

  struct NewEntry {
    var crc: UInt32 = 0
    var size: UInt64 = 0
    var compressedSize: UInt64 = 0
    var dosTime: UInt16 = 0
    var dosDate: UInt16 = 0
    var unixTime: UInt32?
    var versionNeeded: UInt16 = 20
  }

  private func writeEntry(
    _ record: ZipLayout.Record, localExtra: Data, from file: URL, modified: Date,
    to output: inout Output, progress: (Int64) -> Void
  ) throws -> NewEntry {
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    let declared = try input.seekToEnd()
    try input.seek(toOffset: 0)
    var entry = NewEntry()
    (entry.dosDate, entry.dosTime) = Self.dosStamp(modified)
    entry.unixTime = UInt32(exactly: modified.timeIntervalSince1970.rounded(.down))
    let isWide = declared >= wideEntryFrom
    entry.versionNeeded = isWide ? ZipLayout.Field.versionForZip64 : 20

    var extra = ZipExtra(fields: Self.carried(ZipExtra(localExtra).fields, time: entry.unixTime))
    if isWide {
      // First, so that its place is known when the sizes are written into it.
      extra.fields.insert(.init(id: ZipLayout.Field.zip64ExtraID, data: Data(count: 16)), at: 0)
    }
    guard let extraBytes = extra.serialized, let nameLength = UInt16(exactly: record.name.count)
    else { throw ArchiveUpdateError.unsupported("extra fields too long") }

    let headerAt = output.position
    var header = Data()
    header.appendLE(ZipReader.Signature.localFileHeader)
    header.appendLE(entry.versionNeeded)
    header.appendLE(record.flags & Flag.utf8Name)
    header.appendLE(record.method)
    header.appendLE(entry.dosTime)
    header.appendLE(entry.dosDate)
    header.appendLE(UInt32(0))  // CRC and sizes: written once the data is
    header.appendLE(UInt32(0))
    header.appendLE(UInt32(0))
    header.appendLE(nameLength)
    header.appendLE(UInt16(extraBytes.count))
    try output.write(header + record.name + extraBytes)

    let dataAt = output.position
    try Self.writeData(
      from: input, method: record.method, to: &output, entry: &entry, progress: progress)
    guard entry.size == declared else {
      throw ArchiveUpdateError.checkFailed("the file changed while it was read")
    }
    entry.compressedSize = output.position - dataAt
    try patchLocalHeader(
      at: headerAt, nameLength: Int(nameLength), entry: entry, isWide: isWide, in: &output)
    return entry
  }

  private static func writeData(
    from input: FileHandle, method: UInt16, to output: inout Output, entry: inout NewEntry,
    progress: (Int64) -> Void
  ) throws {
    var checksum = CRC32()
    var size: UInt64 = 0
    func nextChunk() throws -> Data? {
      try Task.checkCancellation()
      guard let data = try input.read(upToCount: chunk), !data.isEmpty else { return nil }
      checksum.update(data)
      size += UInt64(data.count)
      progress(Int64(data.count))
      return data
    }
    if method == ZipReader.Method.stored.rawValue {
      while let data = try nextChunk() { try output.write(data) }
    } else {
      // The filter's closure cannot hold an `inout` value: it writes through a box.
      let sink = OutputBox(output)
      let filter = try OutputFilter(.compress, using: .zlib) { (data: Data?) in
        if let data { try sink.output.write(data) }
      }
      while let data = try nextChunk() { try filter.write(data) }
      try filter.finalize()
      output = sink.output
    }
    entry.crc = checksum.value
    entry.size = size
  }

  private func patchLocalHeader(
    at headerAt: UInt64, nameLength: Int, entry: NewEntry, isWide: Bool, in output: inout Output
  ) throws {
    var numbers = Data()
    numbers.appendLE(entry.crc)
    if isWide {
      numbers.appendLE(ZipLayout.Field.wide32)
      numbers.appendLE(ZipLayout.Field.wide32)
      var sizes = Data()
      sizes.appendLE(entry.size)
      sizes.appendLE(entry.compressedSize)
      // Past the fixed header, the name, and the ZIP64 field's id and length.
      let sizesAt = headerAt + ZipReader.localHeaderSize + UInt64(nameLength) + 4
      try output.overwrite(sizes, at: sizesAt)
    } else {
      guard let compressed = UInt32(exactly: entry.compressedSize),
        let size = UInt32(exactly: entry.size)
      else { throw ArchiveUpdateError.unsupported("entry grew past 4 GB") }
      numbers.appendLE(compressed)
      numbers.appendLE(size)
    }
    try output.overwrite(numbers, at: headerAt + 14)
  }

  /// The extra fields the new entry keeps. A field goes over only when it
  /// says nothing about the old bytes: the owner (0x7875), the Unicode name
  /// and comment (0x7075, 0x6375) and the jar mark (0xCAFE). The two Unix
  /// time fields get the new time. Everything else is dropped: sizes
  /// (ZIP64, written anew), NTFS times, and fields this code does not know,
  /// which may describe the content that is gone.
  static func carried(_ fields: [ZipExtra.Field], time: UInt32?) -> [ZipExtra.Field] {
    var kept: [ZipExtra.Field] = []
    for var field in fields {
      switch field.id {
      case 0x7875, 0x7075, 0x6375, 0xCAFE:
        kept.append(field)
      case 0x5455:  // flags, then modified / accessed / created as the flags say
        guard let time, let flags = field.data.first else { continue }
        if flags & 0x01 != 0, field.data.count >= 5 { field.data.putLE(time, at: 1) }
        if flags & 0x02 != 0, field.data.count >= 9 { field.data.putLE(time, at: 5) }
        kept.append(field)
      case 0x5855:  // accessed, modified, then (local header only) the owner
        guard let time, field.data.count >= 8 else { continue }
        field.data.putLE(time, at: 0)
        field.data.putLE(time, at: 4)
        kept.append(field)
      default:
        continue
      }
    }
    return kept
  }

  /// DOS dates start in 1980 and end in 2107; a date outside is the nearest end.
  static func dosStamp(_ date: Date) -> (date: UInt16, time: UInt16) {
    let parts = Calendar(identifier: .gregorian).dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: date)
    guard let year = parts.year, year >= 1980 else { return ((0 << 9) | (1 << 5) | 1, 0) }
    guard year <= 2107 else { return ((127 << 9) | (12 << 5) | 31, (23 << 11) | (59 << 5) | 29) }
    let day = UInt16((year - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
    let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
    return (day, time)
  }

  // MARK: Output

  /// The new file, written front to back; `overwrite` goes back once.
  struct Output {
    let handle: FileHandle
    private(set) var position: UInt64 = 0

    init(handle: FileHandle) { self.handle = handle }

    mutating func write(_ data: Data) throws {
      try handle.write(contentsOf: data)
      position += UInt64(data.count)
    }

    func overwrite(_ data: Data, at offset: UInt64) throws {
      try handle.seek(toOffset: offset)
      try handle.write(contentsOf: data)
      try handle.seek(toOffset: position)
    }

    mutating func copy(
      from source: FileHandle, at offset: UInt64, length: UInt64, progress: (Int64) -> Void
    ) throws {
      var reader = BoundedReader(handle: source, offset: offset, length: length)
      while let data = try reader.next(ZipUpdater.chunk) {
        try Task.checkCancellation()
        try write(data)
        progress(Int64(data.count))
      }
    }
  }

  private final class OutputBox {
    var output: Output
    init(_ output: Output) { self.output = output }
  }
}

extension Range where Bound == UInt64 {
  var byteCount: UInt64 { upperBound - lowerBound }
}
