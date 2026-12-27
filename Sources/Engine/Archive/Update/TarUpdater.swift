import CommonCrypto
import Foundation

/// Writes a tar stream again with one file's content replaced. Every block
/// of every other entry goes over as it is: headers of any dialect, links,
/// owners, extended headers. The replaced entry keeps its own header with a
/// new size, date and checksum. Works on the uncompressed stream; the
/// compression around it is the caller's.
struct TarUpdater {
  static let block = TarReader.blockSize
  static let copyChunk = 1 << 20
  /// The largest size and date eleven octal digits hold (8 GiB less one).
  static let maxOctal: Int64 = 0o77_777_777_777
  /// The end mark: two blocks of zeros.
  static let endMark = 2 * block
  /// Archivers pad the file to a whole number of records of this size.
  static let record = 20 * block

  /// Where the parts of the new stream are, for the check that follows.
  struct Outcome: Equatable {
    /// Bytes before the replaced entry's first header, the same in both streams.
    var prefixLength: UInt64 = 0
    /// The replaced entry's headers and data in the old and the new stream.
    var oldEntryLength: UInt64 = 0
    var newEntryLength: UInt64 = 0
    /// Bytes between the replaced entry and the end mark, the same in both.
    var suffixLength: UInt64 = 0
    /// What follows the last entry was copied as it is (it was not only zeros).
    var tailIsCopied = false
    var length: UInt64 = 0
    /// SHA-256 of the whole new stream.
    var digest = Data()
  }

  /// Reads the old stream from `source` to its end and writes the new one to
  /// `output`, which must not exist. `path` is the entry's path as the index
  /// has it.
  static func rewrite(
    _ source: inout any ByteSource, replacing path: String, with file: URL, modified: Date,
    to output: URL, progress: (Int64) -> Void
  ) throws -> Outcome {
    guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: output.path])
    }
    var out = Output(handle: try FileHandle(forWritingTo: output))
    defer { try? out.handle.close() }
    var outcome = Outcome()
    var pending: [Meta] = []
    var found = false
    var sawHeader = false
    while true {
      try Task.checkCancellation()
      let block = try source.read(Self.block)
      if block.isEmpty || block.allSatisfy({ $0 == 0 }) {
        guard found else { throw ArchiveUpdateError.entryChanged }
        // Headers for an entry that never came (a global one may stand last).
        for item in pending { try out.write(item.bytes) }
        outcome.suffixLength = out.position - outcome.prefixLength - outcome.newEntryLength
        try writeTail(first: block, from: &source, to: &out, outcome: &outcome)
        break
      }
      guard block.count == Self.block else { throw ArchiveReadError.truncated }
      guard let header = TarHeader(block: block) else {
        throw ArchiveReadError.corrupt(sawHeader ? "bad tar header" : "not a tar archive")
      }
      sawHeader = true
      if Meta.types.contains(header.typeFlag) {
        pending.append(try Meta(header: header, block: block, from: &source))
        guard pending.count <= maxPendingHeaders else {
          throw ArchiveUpdateError.unsupported("too many tar header records")
        }
        continue
      }
      let described = Described(header: header, block: block, meta: pending)
      pending = []
      guard described.path == path else {
        try out.write(described.metaBytes + block)
        try out.copy(from: &source, count: described.paddedSize, progress: progress)
        continue
      }
      guard !found else { throw ArchiveUpdateError.duplicateName }
      found = true
      outcome.prefixLength = out.position
      outcome.oldEntryLength =
        UInt64(described.metaBytes.count + Self.block) + UInt64(described.paddedSize)
      try source.skip(Int(described.paddedSize))
      try writeEntry(described, from: file, modified: modified, to: &out, progress: progress)
      outcome.newEntryLength = out.position - outcome.prefixLength
    }
    try out.handle.synchronize()
    outcome.length = out.position
    outcome.digest = out.finishDigest()
    return outcome
  }

  /// Headers held in memory for the entry they stand before. Tools write
  /// four at most; each may be `TarReader.maxPaxRecord` long, so a crafted
  /// row of them must not fill the memory.
  private static let maxPendingHeaders = 32

  // MARK: Entries

  /// A header that describes the entry after it (a long name, extended
  /// attributes) or all entries after it, with its data blocks.
  struct Meta {
    static let types: Set<Character> = ["L", "K", "x", "g"]

    let type: Character
    let block: Data
    /// The header's data, without the padding to a whole block.
    let payload: Data
    /// With the padding as it is: not every tool fills it with zeros.
    let padded: Data

    init(header: TarHeader, block: Data, from source: inout any ByteSource) throws {
      // The reader holds a name or an extended header to this size; a
      // global header or a link target is only carried over, in memory.
      guard header.size <= Int64(TarReader.maxPaxRecord) else {
        throw ArchiveUpdateError.unsupported("oversized tar header record")
      }
      let padded = TarUpdater.padded(header.size)
      let data = try source.read(Int(padded))
      guard data.count == Int(padded) else { throw ArchiveReadError.truncated }
      type = header.typeFlag
      self.block = block
      payload = data.prefix(Int(header.size))
      self.padded = data
    }

    var bytes: Data { block + padded }
  }

  /// One entry as the reader lists it: the path and size that its headers
  /// give together.
  struct Described {
    let header: TarHeader
    let block: Data
    let meta: [Meta]
    let pax: [String: String]
    /// The index's form of the path; nil for a name the index refuses.
    let path: String?
    let paddedSize: Int64

    init(header: TarHeader, block: Data, meta: [Meta]) {
      self.header = header
      self.block = block
      self.meta = meta
      var pax: [String: String] = [:]
      var longName: String?
      for item in meta {
        if item.type == "x" { pax = TarReader.parsePax(item.payload) }
        if item.type == "L" {
          longName = String(decoding: item.payload.prefix { $0 != 0 }, as: UTF8.self)
        }
      }
      self.pax = pax
      path = ArchiveIndex.normalize(pax["path"] ?? longName ?? header.name)
      let size = pax["size"].flatMap { Int64($0) } ?? header.size
      paddedSize = TarReader.isPlausibleSize(size) ? TarUpdater.padded(size) : 0
    }

    var metaBytes: Data { meta.reduce(into: Data()) { $0.append($1.bytes) } }

    var isRegularFile: Bool {
      header.typeFlag == "0" || header.typeFlag == "\0" || header.typeFlag == "7"
    }
  }

  private static func writeEntry(
    _ entry: Described, from file: URL, modified: Date, to out: inout Output,
    progress: (Int64) -> Void
  ) throws {
    // A sparse entry's data is a map plus pieces, not the file's bytes.
    guard entry.isRegularFile, !entry.pax.keys.contains(where: { $0.hasPrefix("GNU.sparse") })
    else { throw ArchiveUpdateError.unsupported("not a plain file entry") }
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    let size = Int64(try input.seekToEnd())
    try input.seek(toOffset: 0)
    for item in entry.meta {
      guard item.type == "x" else {
        try out.write(item.bytes)
        continue
      }
      let records = try TarPax.updated(item.payload, size: size, modified: modified)
      guard !records.isEmpty else { continue }  // it only said the old size or date
      try out.write(TarHeaderPatch.apply(to: item.block, size: Int64(records.count), time: nil))
      try out.write(records + Data(count: Int(padding(Int64(records.count)))))
    }
    let seconds = Int64(modified.timeIntervalSince1970.rounded(.down))
    try out.write(TarHeaderPatch.apply(to: entry.block, size: size, time: seconds))
    var written: Int64 = 0
    while let data = try input.readPiece(copyChunk) {
      try Task.checkCancellation()
      try out.write(data)
      written += Int64(data.count)
      progress(Int64(data.count))
    }
    guard written == size else {
      throw ArchiveUpdateError.checkFailed("the file changed while it was read")
    }
    try out.write(Data(count: Int(padding(size))))
  }

  // MARK: The end of the archive

  /// What follows the last entry. Only zeros (the end mark and padding):
  /// the mark is written again, and the stream is padded to whole records
  /// when the old one was. Anything else (a second archive appended, a
  /// writer's trailer) is copied as it is.
  private static func writeTail(
    first: Data, from source: inout any ByteSource, to out: inout Output, outcome: inout Outcome
  ) throws {
    var zeros = UInt64(first.count)
    while true {
      let chunk = try source.read(copyChunk)
      if chunk.isEmpty { break }
      if !outcome.tailIsCopied, chunk.allSatisfy({ $0 == 0 }) {
        zeros += UInt64(chunk.count)
        continue
      }
      if !outcome.tailIsCopied {
        outcome.tailIsCopied = true
        try out.writeZeros(zeros)
      }
      try out.write(chunk)
    }
    guard !outcome.tailIsCopied, zeros > 0 else { return }
    try out.writeZeros(min(zeros, UInt64(endMark)))
    let wasWholeRecords = source.position % UInt64(record) == 0
    let over = out.position % UInt64(record)
    if wasWholeRecords, over != 0 { try out.writeZeros(UInt64(record) - over) }
  }

  static func padded(_ size: Int64) -> Int64 { size + padding(size) }

  static func padding(_ size: Int64) -> Int64 {
    let over = size % Int64(block)
    return over == 0 ? 0 : Int64(block) - over
  }

  // MARK: Output

  /// The new stream, written front to back and hashed on the way.
  struct Output {
    let handle: FileHandle
    private(set) var position: UInt64 = 0
    private var digest = CC_SHA256_CTX()

    init(handle: FileHandle) {
      self.handle = handle
      CC_SHA256_Init(&digest)
    }

    mutating func write(_ data: Data) throws {
      guard !data.isEmpty else { return }
      try handle.write(contentsOf: data)
      data.withUnsafeBytes { _ = CC_SHA256_Update(&digest, $0.baseAddress, CC_LONG($0.count)) }
      position += UInt64(data.count)
    }

    mutating func writeZeros(_ count: UInt64) throws {
      var left = count
      while left > 0 {
        let piece = Int(min(left, UInt64(TarUpdater.copyChunk)))
        try write(Data(count: piece))
        left -= UInt64(piece)
      }
    }

    mutating func copy(
      from source: inout any ByteSource, count: Int64, progress: (Int64) -> Void
    ) throws {
      var left = count
      while left > 0 {
        try Task.checkCancellation()
        let data = try source.read(Int(min(left, Int64(TarUpdater.copyChunk))))
        if data.isEmpty { throw ArchiveReadError.truncated }
        try write(data)
        left -= Int64(data.count)
        progress(Int64(data.count))
      }
    }

    mutating func finishDigest() -> Data {
      var bytes = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
      CC_SHA256_Final(&bytes, &digest)
      return Data(bytes)
    }
  }
}

/// The numbers of a tar header that change with its entry's content.
enum TarHeaderPatch {
  private static let sizeField = 124..<136
  private static let timeField = 136..<148
  private static let checksumField = 148..<156

  /// `block` with a new size, a new date when one is given, and the
  /// checksum that follows from them. Every other byte stays.
  static func apply(to block: Data, size: Int64, time: Int64?) -> Data {
    var bytes = [UInt8](block)
    put(size, into: &bytes, at: sizeField)
    if let time { put(max(0, time), into: &bytes, at: timeField) }
    for index in checksumField { bytes[index] = 0x20 }
    let sum = bytes.reduce(0) { $0 + Int($1) }
    // Six octal digits, a NUL and a space: the form every tar writes.
    let digits = Array(octal(Int64(sum), width: 6).utf8)
    bytes.replaceSubrange(checksumField, with: digits + [0, 0x20])
    return Data(bytes)
  }

  /// Octal text with a NUL at the end, or, for a number that does not fit,
  /// the binary form of the field, which every current reader takes.
  private static func put(_ value: Int64, into bytes: inout [UInt8], at field: Range<Int>) {
    if value <= TarUpdater.maxOctal {
      bytes.replaceSubrange(field, with: Array(octal(value, width: field.count - 1).utf8) + [0])
      return
    }
    var binary = [UInt8](repeating: 0, count: field.count)
    binary[0] = 0x80
    var rest = UInt64(value)
    for index in stride(from: field.count - 1, to: 0, by: -1) {
      binary[index] = UInt8(rest & 0xFF)
      rest >>= 8
    }
    bytes.replaceSubrange(field, with: binary)
  }

  private static func octal(_ value: Int64, width: Int) -> String {
    let digits = String(value, radix: 8)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
  }
}

/// The records of a pax extended header: `<length> <key>=<value>\n`.
enum TarPax {
  /// The header's records for an entry whose content changed: `size` goes
  /// (the main header says it, or it is written again when the header's
  /// field cannot hold it), `mtime` takes the new date, the rest stays.
  static func updated(_ payload: Data, size: Int64, modified: Date) throws -> Data {
    var out = Data()
    var understood = 0
    for record in TarReader.paxRecords(payload) {
      understood += record.bytes.count
      if record.body.starts(with: "size=".utf8) { continue }
      if record.body.starts(with: "mtime=".utf8) {
        out.append(Self.record("mtime", time(modified)))
      } else {
        out.append(contentsOf: record.bytes)
      }
    }
    // What cannot be read cannot be carried over in its new place either.
    guard understood == payload.count else {
      throw ArchiveUpdateError.unsupported("damaged extended header")
    }
    if size > TarUpdater.maxOctal { out.append(record("size", String(size))) }
    return out
  }

  /// The record's length counts its own digits, so it is found by trying.
  static func record(_ key: String, _ value: String) -> Data {
    let body = " \(key)=\(value)\n"
    var length = body.utf8.count + 1
    while String(length).utf8.count + body.utf8.count != length { length += 1 }
    return Data("\(length)\(body)".utf8)
  }

  /// Seconds with the fraction a file's date has, without trailing zeros.
  static func time(_ date: Date) -> String {
    let total = date.timeIntervalSince1970
    let seconds = total.rounded(.down)
    let nanoseconds = Int(((total - seconds) * 1_000_000_000).rounded(.down))
    let whole = String(Int64(seconds))
    guard nanoseconds > 0 else { return whole }
    var fraction = String(nanoseconds)
    fraction = String(repeating: "0", count: 9 - fraction.count) + fraction
    while fraction.hasSuffix("0") { fraction.removeLast() }
    return "\(whole).\(fraction)"
  }
}
