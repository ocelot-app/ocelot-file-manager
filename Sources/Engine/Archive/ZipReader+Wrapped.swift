import Foundation

/// Zip archives that go past 4 GB without ZIP64. Some writers, the system's
/// own among them, keep only the low 32 bits of each size and offset, and the
/// low 16 bits of the entry count, instead of writing ZIP64 records. What the
/// file's layout tells is recovered here; a deflate entry's real size is
/// known only once it is inflated, so extraction allows for it
/// (`ExtractionSink`) and the CRC checks the result.
extension ZipReader {
  /// Every 32-bit size and offset wraps at this value.
  static let wrapModulus: UInt64 = 1 << 32
  /// The 16-bit entry count wraps at this value.
  static let countModulus = 1 << 16
  /// Deflate's largest possible expansion: a stream of 258-byte matches.
  /// A wrapped size can never exceed this many times the compressed size.
  static let maxDeflateRatio: Int64 = 1_032
  /// No deflate encoder doubles its input: data at least half the compressed
  /// size went in, which tells a size that wrapped from one that did not.
  static let maxDeflateGrowth: UInt64 = 2
  /// The fixed part of a local header, before its name and extra field.
  static let localHeaderSize: UInt64 = 30

  /// The central directory ends where the end record begins. When the
  /// declared offset is only the low 32 bits of that position, the position wins.
  static func recoveredDirectoryOffset(declared: UInt64, size: UInt64, endRecordAt end: UInt64)
    -> UInt64
  {
    guard size <= end else { return declared }
    let actual = end - size
    guard actual >= wrapModulus, actual % wrapModulus == declared else { return declared }
    return actual
  }

  /// Offsets and sizes of an archive whose data runs past 4 GB without
  /// ZIP64. Entries lie in the file in the order the directory lists them, so
  /// each offset is the first with its low 32 bits, not before the previous
  /// entry's, where `hasLocalHeader` finds that entry's own local header; each
  /// compressed size is the largest with its low 32 bits that still ends
  /// before the next entry.
  static func unwrapped(
    _ entries: [ArchiveEntry], directoryOffset: UInt64,
    hasLocalHeader: (_ offset: UInt64, _ name: String) -> Bool
  ) -> [ArchiveEntry] {
    guard directoryOffset >= wrapModulus else { return entries }  // nothing reached 4 GB
    let offsets = unwrappedOffsets(entries, below: directoryOffset, hasLocalHeader: hasLocalHeader)
    let ends = regionEnds(of: offsets, directoryOffset: directoryOffset)
    return entries.indices.map { index in
      unwrapped(entries[index], offset: offsets[index], regionEnd: ends[index])
    }
  }

  /// The low bits alone cannot tell an offset that wrapped from one that did
  /// not, so each candidate is checked in the file; when none holds the
  /// entry's header the declared offset stays and extraction reports it.
  private static func unwrappedOffsets(
    _ entries: [ArchiveEntry], below limit: UInt64,
    hasLocalHeader: (_ offset: UInt64, _ name: String) -> Bool
  ) -> [UInt64] {
    var previous: UInt64 = 0
    return entries.map { entry in
      guard case .zip(let declared, _, _, _, _, _) = entry.locator else { return previous }
      var candidate = declared
      var found: UInt64?
      while declared < wrapModulus, candidate < limit, found == nil {
        if candidate >= previous, hasLocalHeader(candidate, entry.path) { found = candidate }
        candidate += wrapModulus
      }
      let offset = found ?? declared
      previous = max(previous, offset)
      return offset
    }
  }

  /// Whether the local header of an entry named `name` starts at `offset`.
  /// A read that fails is simply not that header.
  static func hasLocalHeader(
    _ handle: FileHandle, at offset: UInt64, named name: String, fileSize: UInt64
  ) -> Bool {
    guard offset < fileSize, fileSize - offset >= localHeaderSize else { return false }
    do {
      try handle.seek(toOffset: offset)
      guard let header = try handle.read(upToCount: Int(localHeaderSize)),
        header.count == Int(localHeaderSize)
      else { return false }
      var cursor = ByteCursor(header)
      guard try cursor.u32() == Signature.localFileHeader else { return false }
      _ = try cursor.bytes(22)  // versions, flags, method, time, CRC and sizes
      let nameLength = Int(try cursor.u16())
      guard let nameBytes = try handle.read(upToCount: nameLength), nameBytes.count == nameLength
      else { return false }
      return decodeName(nameBytes) == name
    } catch {
      return false
    }
  }

  /// Where each entry's bytes must end: at the next entry in the file, or at
  /// the central directory after the last one.
  private static func regionEnds(of offsets: [UInt64], directoryOffset: UInt64) -> [UInt64] {
    let order = offsets.indices.sorted { offsets[$0] < offsets[$1] }
    var ends = [UInt64](repeating: directoryOffset, count: offsets.count)
    for (position, index) in order.enumerated() where position + 1 < order.count {
      ends[index] = offsets[order[position + 1]]
    }
    return ends
  }

  private static func unwrapped(_ entry: ArchiveEntry, offset: UInt64, regionEnd: UInt64)
    -> ArchiveEntry
  {
    guard
      case .zip(_, let method, let flags, let crc, let declaredCompressed, let dosTime) =
        entry.locator
    else { return entry }
    // By subtraction: the offset is the archive's word and can be any number.
    let region = regionEnd > offset ? regionEnd - offset : 0
    let room = region > localHeaderSize ? region - localHeaderSize : 0
    let compressed = largest(declaredCompressed, notAbove: room)
    var size = UInt64(max(entry.size, 0))
    if !entry.isEncrypted, method == Method.stored.rawValue {
      size = compressed
    } else if !entry.isEncrypted, method == Method.deflate.rawValue {
      size = smallest(size, notBelow: compressed / maxDeflateGrowth)
    }
    var copy = ArchiveEntry(
      path: entry.path, isDirectory: entry.isDirectory, size: Int64(clamping: size),
      modified: entry.modified, isEncrypted: entry.isEncrypted,
      isExtractable: entry.isExtractable,
      locator: .zip(
        localHeaderOffset: offset, method: method, flags: flags, crc32: crc,
        compressedSize: compressed, dosTime: dosTime))
    copy.aesStrength = entry.aesStrength
    copy.isSymbolicLink = entry.isSymbolicLink
    copy.special = entry.special
    copy.isExecutable = entry.isExecutable
    return copy
  }

  /// The largest value with `low`'s 32 bits that is at most `room`; `low`
  /// itself when it is not a 32-bit value or does not fit at all.
  static func largest(_ low: UInt64, notAbove room: UInt64) -> UInt64 {
    guard low < wrapModulus, low <= room else { return low }
    return low + (room - low) / wrapModulus * wrapModulus
  }

  /// The smallest value with `low`'s 32 bits that is at least `floor`.
  static func smallest(_ low: UInt64, notBelow floor: UInt64) -> UInt64 {
    guard low < wrapModulus, low < floor else { return low }
    return low + (floor - low + wrapModulus - 1) / wrapModulus * wrapModulus
  }
}
