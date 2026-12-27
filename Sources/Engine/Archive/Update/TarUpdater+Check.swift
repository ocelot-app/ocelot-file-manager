import CommonCrypto
import Foundation

/// The new tar stream is read beside the old one before it is used: what
/// lies outside the replaced entry must be the same bytes, and the entry
/// must hold the changed file.
extension TarUpdater {
  /// `old` is the old stream from its start; `new` the file `rewrite` wrote.
  /// Returns the replaced entry as a listing of the new stream gives it.
  static func check(
    _ new: URL, against old: inout any ByteSource, outcome: Outcome, file: URL,
    progress: (Int64) -> Void
  ) throws -> ArchiveEntryMark {
    var fresh: any ByteSource = try FileByteSource(url: new)
    try compare(&old, &fresh, count: outcome.prefixLength, progress: progress)
    try old.skip(Int(outcome.oldEntryLength))
    let mark = try checkEntry(in: &fresh, length: outcome.newEntryLength, file: file)
    try compare(&old, &fresh, count: outcome.suffixLength, progress: progress)
    if outcome.tailIsCopied {
      try compareToEnd(&old, &fresh)
    } else {
      try expectZerosToEnd(&old)
      try expectZerosToEnd(&fresh)
    }
    guard fresh.position == outcome.length else {
      throw ArchiveUpdateError.checkFailed("length of the new archive")
    }
    return mark
  }

  private static func compare(
    _ old: inout any ByteSource, _ new: inout any ByteSource, count: UInt64,
    progress: (Int64) -> Void
  ) throws {
    var left = count
    while left > 0 {
      try Task.checkCancellation()
      let size = Int(min(left, UInt64(copyChunk)))
      let expected = try old.read(size)
      let found = try new.read(size)
      guard expected.count == size, expected == found else {
        throw ArchiveUpdateError.checkFailed("copied blocks differ")
      }
      left -= UInt64(size)
      progress(Int64(size))
    }
  }

  private static func compareToEnd(_ old: inout any ByteSource, _ new: inout any ByteSource) throws
  {
    while true {
      let expected = try old.read(copyChunk)
      let found = try new.read(copyChunk)
      guard expected == found else { throw ArchiveUpdateError.checkFailed("end of the archive") }
      if expected.isEmpty { return }
    }
  }

  private static func expectZerosToEnd(_ stream: inout any ByteSource) throws {
    while true {
      let data = try stream.read(copyChunk)
      if data.isEmpty { return }
      guard data.allSatisfy({ $0 == 0 }) else {
        throw ArchiveUpdateError.checkFailed("end of the archive")
      }
    }
  }

  /// The replaced entry in the new stream: its headers must read as a file
  /// of the changed file's size, and its data must be the file's bytes.
  private static func checkEntry(in new: inout any ByteSource, length: UInt64, file: URL) throws
    -> ArchiveEntryMark
  {
    let start = new.position
    var pending: [Meta] = []
    var mark: ArchiveEntryMark?
    while mark == nil {
      let block = try new.read(Self.block)
      guard block.count == Self.block, let header = TarHeader(block: block) else {
        throw ArchiveUpdateError.checkFailed("new entry's header")
      }
      if Meta.types.contains(header.typeFlag) {
        pending.append(try Meta(header: header, block: block, from: &new))
        continue
      }
      let entry = Described(header: header, block: block, meta: pending)
      let input = try FileHandle(forReadingFrom: file)
      defer { try? input.close() }
      let size = Int64(try input.seekToEnd())
      try input.seek(toOffset: 0)
      guard entry.isRegularFile, entry.paddedSize == padded(size) else {
        throw ArchiveUpdateError.checkFailed("new entry's size")
      }
      var left = size
      while left > 0 {
        try Task.checkCancellation()
        let count = Int(min(left, Int64(copyChunk)))
        guard try new.read(count) == (try input.readPiece(count) ?? Data()) else {
          throw ArchiveUpdateError.checkFailed("new entry's content")
        }
        left -= Int64(count)
      }
      try new.skip(Int(padding(size)))
      // The date as `TarReader` reads it: the extended header's, else the header's.
      let modified =
        entry.pax["mtime"].flatMap { Double($0) } ?? header.modified?.timeIntervalSince1970
      mark = ArchiveEntryMark(size: size, modified: modified, crc32: nil)
    }
    guard let mark, new.position - start == length else {
      throw ArchiveUpdateError.checkFailed("new entry's length")
    }
    return mark
  }

  /// SHA-256 of everything `source` still holds.
  static func digest(of source: inout any ByteSource) throws -> Data {
    var context = CC_SHA256_CTX()
    CC_SHA256_Init(&context)
    while true {
      try Task.checkCancellation()
      let data = try source.read(copyChunk)
      if data.isEmpty { break }
      data.withUnsafeBytes { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
    }
    var bytes = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&bytes, &context)
    return Data(bytes)
  }
}
