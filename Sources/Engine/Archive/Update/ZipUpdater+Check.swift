import Foundation

/// The new zip file is read back before it takes the old one's place: its
/// directory must list the same entries, every other entry's bytes must be
/// the old file's, and the new entry must extract to the changed file.
extension ZipUpdater {
  /// `scratch` is a folder of this run's own, for the new entry's extraction.
  static func check(
    _ new: URL, against old: URL, outcome: Outcome, file: URL, scratch: URL,
    progress: (Int64) -> Void
  ) throws {
    let oldEntries = try ZipReader(fileURL: old).readEntries()
    let newReader = try ZipReader(fileURL: new)
    let newEntries = try newReader.readEntries()
    guard oldEntries.count == newEntries.count, oldEntries.count == outcome.layout.records.count
    else { throw ArchiveUpdateError.checkFailed("entry count") }
    var offsets = [UInt64](repeating: 0, count: oldEntries.count)
    for region in outcome.regions {
      offsets[region.index] = region.newOffset
      // The reader found the old entry by itself: a wrong offset in the
      // writer would otherwise be compared with itself.
      guard case .zip(region.oldOffset, _, _, _, _, _) = oldEntries[region.index].locator else {
        throw ArchiveUpdateError.checkFailed("entry \(region.index) read elsewhere")
      }
    }
    for index in oldEntries.indices where index != outcome.target {
      guard newEntries[index] == moved(oldEntries[index], to: offsets[index]) else {
        throw ArchiveUpdateError.checkFailed("entry \(index) differs")
      }
    }
    try compareBytes(of: new, with: old, outcome: outcome, progress: progress)
    try checkNewEntry(
      newEntries[outcome.target], was: oldEntries[outcome.target], reader: newReader, file: file,
      scratch: scratch)
  }

  /// `entry` as the directory must list it at its new offset.
  private static func moved(_ entry: ArchiveEntry, to offset: UInt64) -> ArchiveEntry {
    guard case .zip(_, let method, let flags, let crc, let compressed, let dosTime) = entry.locator
    else { return entry }
    var copy = ArchiveEntry(
      path: entry.path, isDirectory: entry.isDirectory, size: entry.size,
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

  /// What lies before the first entry, every other entry's local record,
  /// and the archive's comment.
  private static func compareBytes(
    of new: URL, with old: URL, outcome: Outcome, progress: (Int64) -> Void
  ) throws {
    let oldHandle = try FileHandle(forReadingFrom: old)
    defer { try? oldHandle.close() }
    let newHandle = try FileHandle(forReadingFrom: new)
    defer { try? newHandle.close() }
    try compare(
      oldHandle, at: 0, newHandle, at: 0, length: outcome.prefixLength, progress: progress)
    for region in outcome.regions where region.index != outcome.target {
      try compare(
        oldHandle, at: region.oldOffset, newHandle, at: region.newOffset, length: region.length,
        progress: progress)
    }
    let newLayout = try ZipLayout.read(newHandle, fileSize: try newHandle.seekToEnd())
    guard newLayout.comment == outcome.layout.comment else {
      throw ArchiveUpdateError.checkFailed("archive comment")
    }
    try compareRecords(newLayout.records, with: outcome)
  }

  /// The parts of the directory the reader does not show: comments, extra
  /// fields, versions and attributes.
  private static func compareRecords(_ records: [ZipLayout.Record], with outcome: Outcome) throws {
    typealias Field = ZipLayout.Field
    let old = outcome.layout.records
    guard records.count == old.count else { throw ArchiveUpdateError.checkFailed("entry count") }
    for (index, record) in records.enumerated() {
      let isTarget = index == outcome.target
      // What an update may change: where the entry is, how that is written,
      // and for the replaced entry its numbers.
      var free = [
        Field.versionNeeded..<Field.flags, Field.extraLength..<(Field.extraLength + 2),
        Field.localOffset..<Field.headerSize,
      ]
      if isTarget { free += [Field.flags..<Field.method, Field.time..<Field.extraLength] }
      guard record.name == old[index].name, record.comment == old[index].comment,
        blanked(record.header, free) == blanked(old[index].header, free),
        isTarget || otherFields(record) == otherFields(old[index])
      else { throw ArchiveUpdateError.checkFailed("directory record \(index) differs") }
    }
  }

  private static func blanked(_ header: Data, _ ranges: [Range<Int>]) -> [UInt8] {
    var bytes = [UInt8](header)
    for range in ranges {
      for position in range { bytes[position] = 0 }
    }
    return bytes
  }

  private static func otherFields(_ record: ZipLayout.Record) -> [ZipExtra.Field] {
    ZipExtra(record.extra).fields.filter { $0.id != ZipLayout.Field.zip64ExtraID }
  }

  private static func compare(
    _ old: FileHandle, at oldOffset: UInt64, _ new: FileHandle, at newOffset: UInt64,
    length: UInt64, progress: (Int64) -> Void
  ) throws {
    var oldReader = BoundedReader(handle: old, offset: oldOffset, length: length)
    var newReader = BoundedReader(handle: new, offset: newOffset, length: length)
    while let expected = try oldReader.next(chunk) {
      try Task.checkCancellation()
      guard let found = try newReader.next(expected.count), found == expected else {
        throw ArchiveUpdateError.checkFailed("copied bytes differ")
      }
      progress(Int64(expected.count))
    }
  }

  /// The reader that will serve the archive later extracts the new entry
  /// now: its size and CRC are checked on the way, and the bytes must be
  /// the changed file's.
  private static func checkNewEntry(
    _ entry: ArchiveEntry, was old: ArchiveEntry, reader: ZipReader, file: URL, scratch: URL
  ) throws {
    guard entry.path == old.path, !entry.isEncrypted, entry.isExtractable,
      entry.isExecutable == old.isExecutable
    else { throw ArchiveUpdateError.checkFailed("new entry") }
    let extracted = scratch.appendingPathComponent("check")
    defer { try? FileManager.default.removeItem(at: extracted) }
    do {
      try reader.extract(entry, to: extracted, password: nil, progress: { _ in })
    } catch let error as ArchiveReadError {
      throw ArchiveUpdateError.checkFailed("new entry does not extract: \(error)")
    }
    guard try FileComparison.sameBytes(extracted, file) else {
      throw ArchiveUpdateError.checkFailed("new entry's content")
    }
  }
}

/// Two files, compared byte for byte in chunks.
enum FileComparison {
  static let chunk = 1 << 20

  static func sameBytes(_ first: URL, _ second: URL) throws -> Bool {
    let one = try FileHandle(forReadingFrom: first)
    defer { try? one.close() }
    let other = try FileHandle(forReadingFrom: second)
    defer { try? other.close() }
    while true {
      try Task.checkCancellation()
      let expected = try one.readPiece(chunk) ?? Data()
      let found = try other.readPiece(chunk) ?? Data()
      guard expected == found else { return false }
      if expected.isEmpty { return true }
    }
  }
}
