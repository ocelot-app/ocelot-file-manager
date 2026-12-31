import Foundation

/// ustar / GNU / pax tar, plain or wrapped in gzip or xz.
/// A compressed tar has no table of contents: listing streams the whole
/// archive once (headers read, data skipped), and extraction streams again up
/// to the wanted offsets — so several entries are extracted in ONE pass.
struct TarReader: ArchiveReader {
  static let blockSize = 512
  /// Pax `path=` records longer than this are not file names.
  static let maxPaxRecord = 64 * 1_024
  /// A compressed tar of empty headers expands ~500:1; past this many entries
  /// the listing is refused (same ceiling as the zip reader).
  static let maxEntries = 2_000_000
  /// No member is a pebibyte: a larger declared size is a corrupt header, and
  /// the bound keeps every offset sum below `Int64.max`.
  static let maxEntrySize: Int64 = 1 << 50
  /// The owner's execute bit of a header's mode: the entry is a program or a script.
  static let ownerExecute: Int64 = 0o100

  private let fileURL: URL
  private let format: ArchiveFormat
  private let maxEntries: Int

  init(fileURL: URL) throws {
    try self.init(fileURL: fileURL, format: try ArchiveFormat.detect(fileURL: fileURL))
  }

  init(fileURL: URL, format: ArchiveFormat, maxEntries: Int = TarReader.maxEntries) throws {
    self.fileURL = fileURL
    self.format = format
    self.maxEntries = maxEntries
  }

  private func openSource() throws -> any ByteSource {
    switch format {
    case .tarGzip:
      return try DecompressingByteSource(url: fileURL, container: .gzip)
    case .tarXz:
      return try DecompressingByteSource(url: fileURL, container: .xz)
    default: return try FileByteSource(url: fileURL)
    }
  }

  // MARK: Listing

  func readEntries() throws -> [ArchiveEntry] {
    var source = try openSource()
    var entries: [ArchiveEntry] = []
    var pendingLongName: String?
    var paxOverrides: [String: String] = [:]
    var sawHeader = false
    while true {
      try Task.checkCancellation()  // a compressed tar streams the whole file: the user may leave
      let block = try source.read(Self.blockSize)
      if block.isEmpty || block.allSatisfy({ $0 == 0 }) { break }  // end-of-archive marker (or EOF)
      guard block.count == Self.blockSize else { throw ArchiveReadError.truncated }
      guard let header = TarHeader(block: block) else {
        if !sawHeader { throw ArchiveReadError.corrupt("not a tar archive") }
        throw ArchiveReadError.corrupt("bad tar header")
      }
      sawHeader = true
      guard entries.count < maxEntries else { throw ArchiveReadError.corrupt("too many entries") }
      let dataOffset = source.position
      if try Self.consumeIfMetaHeader(
        header, from: &source, longName: &pendingLongName, pax: &paxOverrides)
      {
        continue
      }
      let (entry, dataSize) = try Self.entry(
        header, at: dataOffset, longName: pendingLongName, pax: paxOverrides)
      entries.append(entry)
      pendingLongName = nil
      paxOverrides = [:]
      try source.skip(Int(Self.roundUp(dataSize)))
    }
    return entries
  }

  /// A header that describes the next entry (GNU long name, pax) or nothing
  /// to list (long link target, pax global): read or skipped. False for a
  /// header of an entry.
  private static func consumeIfMetaHeader(
    _ header: TarHeader, from source: inout any ByteSource, longName: inout String?,
    pax: inout [String: String]
  ) throws -> Bool {
    let paddedSize = Int(roundUp(header.size))
    switch header.typeFlag {
    case "L":  // GNU long name: the data is the name
      longName = try readText(&source, length: header.size)
      try source.skip(paddedSize - Int(header.size))
    case "x":  // pax extended header for the next entry
      pax = parsePax(try readBytes(&source, length: header.size))
      try source.skip(paddedSize - Int(header.size))
    case "K", "g":  // GNU long link target, pax global header: not needed
      try source.skip(paddedSize)
    default:
      return false
    }
    return true
  }

  /// The entry a header describes, with what a long name or pax header said
  /// before it (path, size and date there win over the header's own), and
  /// the size of the data that follows the header (a folder lists as 0).
  private static func entry(
    _ header: TarHeader, at dataOffset: UInt64, longName: String?, pax: [String: String]
  ) throws -> (entry: ArchiveEntry, dataSize: Int64) {
    let path = pax["path"] ?? longName ?? header.name
    let size = pax["size"].flatMap { Int64($0) } ?? header.size
    guard isPlausibleSize(size) else { throw ArchiveReadError.corrupt("bad entry size") }
    let mtime =
      pax["mtime"].flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil }
      .map { Date(timeIntervalSince1970: $0) } ?? header.modified
    let isDirectory = header.typeFlag == "5" || path.hasSuffix("/")
    let isFile = header.typeFlag == "0" || header.typeFlag == "\0" || header.typeFlag == "7"
    var entry = ArchiveEntry(
      path: path, isDirectory: isDirectory, size: isDirectory ? 0 : size, modified: mtime,
      isExtractable: isFile || isDirectory, locator: .tar(dataOffset: dataOffset))
    if !isFile, !isDirectory { entry.special = Self.special(header.typeFlag) }
    entry.isExecutable = isFile && !isDirectory && header.mode & Self.ownerExecute != 0
    return (entry, size)
  }

  /// "1" is a hard link and "2" a symbolic one; the others are devices and pipes.
  private static func special(_ typeFlag: Character) -> ArchiveEntry.Special {
    typeFlag == "1" || typeFlag == "2" ? .link : .device
  }

  /// Only sizes that passed `isPlausibleSize`: the rounding cannot overflow then.
  private static func roundUp(_ size: Int64) -> Int64 {
    (size + Int64(blockSize) - 1) / Int64(blockSize) * Int64(blockSize)
  }

  static func isPlausibleSize(_ size: Int64) -> Bool { (0...maxEntrySize).contains(size) }

  private static func readBytes(_ source: inout any ByteSource, length: Int64) throws -> Data {
    guard length <= Int64(maxPaxRecord) else {
      throw ArchiveReadError.corrupt("oversized tar header record")
    }
    let data = try source.read(Int(length))
    guard data.count == Int(length) else { throw ArchiveReadError.truncated }
    return data
  }

  private static func readText(_ source: inout any ByteSource, length: Int64) throws -> String {
    let data = try readBytes(&source, length: length)
    return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
  }

  /// pax records: `<length> <key>=<value>\n`; the length counts BYTES of the
  /// whole record, so the parse runs on bytes (names are UTF-8, often non-ASCII).
  static func parsePax(_ data: Data) -> [String: String] {
    var result: [String: String] = [:]
    for record in paxRecords(data) {
      guard let equals = record.body.firstIndex(of: UInt8(ascii: "=")) else { continue }
      let key = String(decoding: record.body[..<equals], as: UTF8.self)
      var value = record.body[(equals + 1)...]
      if value.last == UInt8(ascii: "\n") { value = value.dropLast() }
      result[key] = String(decoding: value, as: UTF8.self)
    }
    return result
  }

  /// One record: all its bytes, and the part after the length.
  struct PaxRecord {
    let bytes: ArraySlice<UInt8>
    let body: ArraySlice<UInt8>
  }

  /// The records up to the first one that is not well formed. The length is
  /// the archive's word: it is compared without adding to it, and a record
  /// must reach past its own length field.
  static func paxRecords(_ data: Data) -> [PaxRecord] {
    var records: [PaxRecord] = []
    var rest = [UInt8](data)[...]
    while let space = rest.firstIndex(of: UInt8(ascii: " ")),
      let length = Int(String(decoding: rest[..<space], as: UTF8.self)),
      length > space - rest.startIndex, length <= rest.count
    {
      let bytes = rest.prefix(length)
      records.append(PaxRecord(bytes: bytes, body: bytes[(space + 1)...]))
      rest = rest.dropFirst(length)
    }
    return records
  }

  // MARK: Extraction

  func extract(
    _ entry: ArchiveEntry, to destination: URL, password: String?, progress: (Int64) -> Void
  ) throws {
    try extract([entry], password: password, destination: { _ in destination }, progress: progress)
  }

  func extract(
    _ entries: [ArchiveEntry], password: String?, destination: (ArchiveEntry) -> URL,
    progress: (Int64) -> Void
  ) throws {
    let wanted = entries.filter { !$0.isDirectory }.sorted { $0.tarOffset < $1.tarOffset }
    guard !wanted.isEmpty else { return }
    var source = try openSource()
    for entry in wanted {
      try Task.checkCancellation()
      guard entry.isExtractable else {
        throw ArchiveReadError.unsupportedEntry("not a regular file")
      }
      guard entry.tarOffset >= source.position else {
        throw ArchiveReadError.corrupt("entries out of order")
      }
      try source.skip(Int(entry.tarOffset - source.position))
      let target = destination(entry)
      var sink = try ExtractionSink(destination: target, declaredSize: entry.size)
      do {
        var remaining = entry.size
        while remaining > 0 {
          let chunk = try source.read(Int(min(remaining, Int64(DecompressingByteSource.chunk))))
          if chunk.isEmpty { throw ArchiveReadError.truncated }
          try sink.write(chunk)
          progress(Int64(chunk.count))
          remaining -= Int64(chunk.count)
        }
        try sink.closeCheckingSize()
      } catch {
        // a partial file must not pass for the entry later
        try? FileManager.default.removeItem(at: target)
        throw error
      }
    }
  }
}

extension ArchiveEntry {
  fileprivate var tarOffset: UInt64 {
    if case .tar(let offset) = locator { return offset }
    return 0
  }
}

/// One 512-byte ustar header. Numeric fields are octal text or GNU base-256.
struct TarHeader {
  let name: String
  /// The permission bits as the archive records them; 0 when unreadable.
  let mode: Int64
  let size: Int64
  let modified: Date?
  let typeFlag: Character

  init?(block: Data) {
    let bytes = [UInt8](block)
    guard bytes.count == TarReader.blockSize else { return nil }
    func field(_ range: Range<Int>) -> [UInt8] { Array(bytes[range]) }
    func text(_ range: Range<Int>) -> String {
      String(decoding: field(range).prefix { $0 != 0 }, as: UTF8.self)
    }
    func number(_ range: Range<Int>) -> Int64? {
      let raw = field(range)
      if let first = raw.first, first & 0x80 != 0 {  // GNU base-256
        return raw.dropFirst().reduce(Int64(first & 0x7F)) { $0 << 8 | Int64($1) }
      }
      let digits = text(range).trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
      return digits.isEmpty ? 0 : Int64(digits, radix: 8)
    }
    // The checksum field counts as spaces; both signed and unsigned sums are accepted.
    let storedChecksum = number(148..<156)
    var unsignedSum: Int64 = 0
    var signedSum: Int64 = 0
    for (index, byte) in bytes.enumerated() {
      let value: UInt8 = (148..<156).contains(index) ? 0x20 : byte
      unsignedSum += Int64(value)
      signedSum += Int64(Int8(bitPattern: value))
    }
    guard let storedChecksum, storedChecksum == unsignedSum || storedChecksum == signedSum else {
      return nil
    }
    guard let size = number(124..<136), TarReader.isPlausibleSize(size) else { return nil }
    let magic = text(257..<262)
    var name = text(0..<100)
    if magic == "ustar" {  // POSIX: prefix field precedes the name
      let prefix = text(345..<500)
      if !prefix.isEmpty { name = prefix + "/" + name }
    }
    self.name = name
    self.mode = number(100..<108) ?? 0
    self.size = size
    self.modified = number(136..<148).map { Date(timeIntervalSince1970: TimeInterval($0)) }
    let flag = bytes[156]
    self.typeFlag = flag == 0 ? "\0" : Character(UnicodeScalar(flag))
  }
}
