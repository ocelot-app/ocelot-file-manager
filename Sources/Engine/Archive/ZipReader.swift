import Compression
import Foundation

/// Pure-Swift zip reader. The central directory sits at the end of the file,
/// so listing reads a few KB however big the archive is; data is touched only
/// on extraction. Stored and deflate entries, ZIP64 sizes/offsets, UTF-8 /
/// CP437 / Latin-1 names, ZipCrypto and WinZip AES decryption.
struct ZipReader: ArchiveReader {
  private let fileURL: URL
  private let fileSize: UInt64
  /// Whether a deflate entry may come out larger than declared by whole
  /// multiples of 4 GB (see `makeSink`). Off where the declared sizes must be
  /// a hard bound, as when a whole archive is unpacked under a size limit.
  var allowsWrappedSizes = true
  /// Where an entry that grows past its listed size must stop.
  var reserve = StartupDiskReserve.system

  /// Larger central directories are refused: a hostile header must not make
  /// the host allocate without bound. 256 MB is ~2 million entries.
  static let maxCentralDirectorySize: UInt64 = 256 * 1_024 * 1_024
  static let maxEntries = 2_000_000

  enum Signature {
    static let endOfCentralDirectory: UInt32 = 0x0605_4B50
    static let zip64Locator: UInt32 = 0x0706_4B50
    static let zip64EndOfCentralDirectory: UInt32 = 0x0606_4B50
    static let centralFileHeader: UInt32 = 0x0201_4B50
    static let localFileHeader: UInt32 = 0x0403_4B50
  }

  enum Method: UInt16 {
    case stored = 0
    case deflate = 8
    case aes = 99
  }

  init(fileURL: URL) throws {
    self.fileURL = fileURL
    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    fileSize = (attributes[.size] as? UInt64) ?? UInt64((attributes[.size] as? Int) ?? 0)
  }

  // MARK: Listing

  func readEntries() throws -> [ArchiveEntry] {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    let directory = try locateCentralDirectory(handle)
    try handle.seek(toOffset: directory.offset)
    guard let data = try handle.read(upToCount: Int(directory.size)),
      UInt64(data.count) == directory.size
    else {
      throw ArchiveReadError.truncated
    }
    var cursor = ByteCursor(data)
    var entries: [ArchiveEntry] = []
    entries.reserveCapacity(min(directory.entryCount, Self.maxReservedEntries))
    guard !directory.isZip64 else {
      for _ in 0..<directory.entryCount {
        guard try cursor.u32() == Signature.centralFileHeader else {
          throw ArchiveReadError.corrupt("bad central header")
        }
        entries.append(try readCentralHeader(&cursor))
      }
      return entries
    }
    // Without ZIP64 the count may have wrapped at 16 bits: every header the
    // directory holds is read, and the count must agree in its low bits.
    while cursor.remaining >= 4, entries.count < Self.maxEntries,
      try cursor.u32() == Signature.centralFileHeader
    {
      entries.append(try readCentralHeader(&cursor))
    }
    guard entries.count % Self.countModulus == directory.entryCount % Self.countModulus else {
      throw ArchiveReadError.corrupt("bad central header")
    }
    return Self.unwrapped(entries, directoryOffset: directory.offset) { offset, name in
      Self.hasLocalHeader(handle, at: offset, named: name, fileSize: fileSize)
    }
  }

  /// Room reserved up front: the count is the archive's claim, and reserving
  /// a hostile claim in full would allocate before a single entry is read.
  private static let maxReservedEntries = 100_000

  private struct CentralDirectory {
    let offset: UInt64
    let size: UInt64
    let entryCount: Int
    /// Values from the ZIP64 record are exact; others may have wrapped.
    let isZip64: Bool
  }

  /// EOCD is within the last 64 KB + 22 bytes (the comment is at most 65 535 bytes).
  private func locateCentralDirectory(_ handle: FileHandle) throws -> CentralDirectory {
    let tailLength = min(fileSize, 65_557)
    try handle.seek(toOffset: fileSize - tailLength)
    guard let tail = try handle.read(upToCount: Int(tailLength)), tail.count >= 22 else {
      throw ArchiveReadError.corrupt("not a zip file")
    }
    guard let eocd = Self.lastOccurrence(of: Signature.endOfCentralDirectory, in: tail) else {
      throw ArchiveReadError.corrupt("no end of central directory")
    }
    var cursor = ByteCursor(tail, at: eocd + 4)
    _ = try cursor.u16()  // this disk
    _ = try cursor.u16()  // directory disk
    _ = try cursor.u16()  // entries on this disk
    var entryCount = UInt64(try cursor.u16())
    var size = UInt64(try cursor.u32())
    var offset = UInt64(try cursor.u32())
    let isAtLimit = entryCount == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF
    // Without a ZIP64 locator the values are what they say: an archive may
    // hold exactly 65 535 entries.
    let locator =
      isAtLimit ? Self.lastOccurrence(of: Signature.zip64Locator, in: tail.prefix(eocd)) : nil
    if let locator {
      (entryCount, size, offset) = try readZip64Directory(handle, tail: tail, locator: locator)
    } else {
      offset = Self.recoveredDirectoryOffset(
        declared: offset, size: size, endRecordAt: fileSize - tailLength + UInt64(eocd))
    }
    guard size <= Self.maxCentralDirectorySize, entryCount <= UInt64(Self.maxEntries) else {
      throw ArchiveReadError.corrupt("central directory too large")
    }
    // Header numbers are the archive's claim, not a fact: compare by subtraction,
    // since `offset + size` can wrap on a hostile 64-bit offset.
    guard offset <= fileSize, size <= fileSize - offset else { throw ArchiveReadError.truncated }
    return CentralDirectory(
      offset: offset, size: size, entryCount: Int(entryCount), isZip64: locator != nil)
  }

  /// The 64-bit entry count, size and offset, from the record the ZIP64
  /// locator (just before the end record) points to.
  private func readZip64Directory(_ handle: FileHandle, tail: Data, locator: Int) throws -> (
    entryCount: UInt64, size: UInt64, offset: UInt64
  ) {
    var locatorCursor = ByteCursor(tail, at: locator + 8)
    let zip64Offset = try locatorCursor.u64()
    guard zip64Offset < fileSize else { throw ArchiveReadError.truncated }
    try handle.seek(toOffset: zip64Offset)
    guard let record = try handle.read(upToCount: 56), record.count == 56 else {
      throw ArchiveReadError.truncated
    }
    var recordCursor = ByteCursor(record)
    guard try recordCursor.u32() == Signature.zip64EndOfCentralDirectory else {
      throw ArchiveReadError.corrupt("bad ZIP64 record")
    }
    _ = try recordCursor.u64()  // record size
    _ = try recordCursor.u16()
    _ = try recordCursor.u16()  // versions
    _ = try recordCursor.u32()
    _ = try recordCursor.u32()  // disks
    _ = try recordCursor.u64()  // entries on this disk
    return (try recordCursor.u64(), try recordCursor.u64(), try recordCursor.u64())
  }

  private static func lastOccurrence(of signature: UInt32, in data: Data) -> Int? {
    let bytes = [UInt8](data)
    let pattern = [
      UInt8(signature & 0xFF), UInt8((signature >> 8) & 0xFF), UInt8((signature >> 16) & 0xFF),
      UInt8(signature >> 24),
    ]
    guard bytes.count >= 4 else { return nil }
    var index = bytes.count - 4
    while index >= 0 {
      if bytes[index] == pattern[0], bytes[index + 1] == pattern[1], bytes[index + 2] == pattern[2],
        bytes[index + 3] == pattern[3]
      {
        return index
      }
      index -= 1
    }
    return nil
  }

  private func readCentralHeader(_ cursor: inout ByteCursor) throws -> ArchiveEntry {
    let versionMadeBy = try cursor.u16()
    _ = try cursor.u16()  // version needed
    let flags = try cursor.u16()
    var method = try cursor.u16()
    let dosTime = try cursor.u16()
    let dosDate = try cursor.u16()
    let crc = try cursor.u32()
    let compressedSize32 = UInt64(try cursor.u32())
    let size32 = UInt64(try cursor.u32())
    let nameLength = Int(try cursor.u16())
    let extraLength = Int(try cursor.u16())
    let commentLength = Int(try cursor.u16())
    _ = try cursor.u16()  // disk number start
    _ = try cursor.u16()  // internal attributes
    let externalAttributes = try cursor.u32()
    let localHeaderOffset32 = UInt64(try cursor.u32())
    let nameBytes = try cursor.bytes(nameLength)
    let extra = try cursor.bytes(extraLength)
    _ = try cursor.bytes(commentLength)

    var fields = ExtraFields(
      size: size32, compressedSize: compressedSize32, localHeaderOffset: localHeaderOffset32)
    try Self.parseExtra(extra, into: &fields)
    let size = fields.size
    let isEncrypted = flags & 0x0001 != 0
    let name = Self.decodeName(nameBytes)
    let unixMode = Self.unixMode(
      versionMadeBy: versionMadeBy, externalAttributes: externalAttributes)
    let isDirectory =
      name.hasSuffix("/") || (externalAttributes & 0x10) != 0 || unixMode == Self.modeDirectory
    let isAES = method == Method.aes.rawValue
    if isAES, let real = fields.aesMethod { method = real }
    // A symlink or device entry is not a file to extract: its bytes are the
    // link target, which would come out as a plain file under the link's name.
    let isRegular = unixMode == nil || unixMode == Self.modeRegular || isDirectory
    let extractable =
      isRegular && Method(rawValue: method) != nil && Method(rawValue: method) != .aes
    var entry = ArchiveEntry(
      path: name, isDirectory: isDirectory, size: Int64(clamping: size),
      modified: Self.date(dosDate: dosDate, dosTime: dosTime),
      isEncrypted: isEncrypted, isExtractable: extractable,
      locator: .zip(
        localHeaderOffset: fields.localHeaderOffset, method: method, flags: flags,
        crc32: crc, compressedSize: fields.compressedSize, dosTime: dosTime))
    if isAES { entry.aesStrength = fields.aesStrength }
    entry.isSymbolicLink = unixMode == Self.modeSymbolicLink
    if !isRegular { entry.special = entry.isSymbolicLink ? .link : .device }
    entry.isExecutable =
      !isDirectory && isRegular
      && Self.permissionBits(versionMadeBy: versionMadeBy, externalAttributes: externalAttributes)
        & Self.ownerExecute != 0
    return entry
  }

  /// What a central header's extra fields can change or add.
  private struct ExtraFields {
    var size: UInt64
    var compressedSize: UInt64
    var localHeaderOffset: UInt64
    var aesMethod: UInt16?
    var aesStrength: UInt8?
  }

  /// ZIP64 (the 64-bit values of the fields that overflowed) and WinZip AES
  /// (the strength and the real compression method). Other fields are skipped.
  private static func parseExtra(_ extra: Data, into fields: inout ExtraFields) throws {
    var extraCursor = ByteCursor(extra)
    while extraCursor.remaining >= 4 {
      let id = try extraCursor.u16()
      let length = Int(try extraCursor.u16())
      guard extraCursor.remaining >= length else { break }
      var field = ByteCursor(try extraCursor.bytes(length))
      switch id {
      case 0x0001:  // ZIP64: only the fields that overflowed are present, in this order
        if fields.size == 0xFFFF_FFFF, field.remaining >= 8 { fields.size = try field.u64() }
        if fields.compressedSize == 0xFFFF_FFFF, field.remaining >= 8 {
          fields.compressedSize = try field.u64()
        }
        if fields.localHeaderOffset == 0xFFFF_FFFF, field.remaining >= 8 {
          fields.localHeaderOffset = try field.u64()
        }
      case 0x9901:  // WinZip AES
        _ = try field.u16()
        _ = try field.u16()  // vendor version, "AE"
        fields.aesStrength = try field.u8()
        fields.aesMethod = try field.u16()  // the real compression method
      default:
        break
      }
    }
  }

  /// The high byte of "version made by" names the host; Unix (3) and macOS
  /// (19) keep the entry's st_mode in the high half of the external attributes.
  static func unixMode(versionMadeBy: UInt16, externalAttributes: UInt32) -> UInt32? {
    let host = versionMadeBy >> 8
    guard host == 3 || host == 19 else { return nil }
    let mode = (externalAttributes >> 16) & 0o170000
    return mode == 0 ? nil : mode
  }

  static let modeRegular: UInt32 = 0o100000
  static let modeDirectory: UInt32 = 0o040000
  static let modeSymbolicLink: UInt32 = 0o120000
  static let ownerExecute: UInt32 = 0o100

  /// The permission bits (`rwx` and setuid/setgid/sticky) of an entry made on
  /// Unix or macOS; 0 for entries from other hosts, which keep none.
  static func permissionBits(versionMadeBy: UInt16, externalAttributes: UInt32) -> UInt32 {
    let host = versionMadeBy >> 8
    guard host == 3 || host == 19 else { return 0 }
    return (externalAttributes >> 16) & 0o7777
  }

  /// Flag bit 11 promises UTF-8; without it names are CP437 by the spec, but
  /// most tools write UTF-8 anyway, so valid UTF-8 wins whatever the flag says
  /// and CP437 is the fallback.
  static func decodeName(_ bytes: Data) -> String {
    if let text = String(data: bytes, encoding: .utf8) { return text }
    let cp437 = String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
    return String(data: bytes, encoding: cp437) ?? String(data: bytes, encoding: .isoLatin1)
      ?? String(decoding: bytes, as: UTF8.self)
  }

  static func date(dosDate: UInt16, dosTime: UInt16) -> Date? {
    guard dosDate != 0 else { return nil }
    var components = DateComponents()
    components.year = 1980 + Int(dosDate >> 9)
    components.month = Int((dosDate >> 5) & 0x0F)
    components.day = Int(dosDate & 0x1F)
    components.hour = Int(dosTime >> 11)
    components.minute = Int((dosTime >> 5) & 0x3F)
    components.second = Int(dosTime & 0x1F) * 2
    return Calendar(identifier: .gregorian).date(from: components)
  }

  // MARK: Extraction

  func extract(
    _ entry: ArchiveEntry, to destination: URL, password: String?, progress: (Int64) -> Void
  ) throws {
    guard
      case .zip(let headerOffset, let method, let flags, let crc, let compressedSize, _) = entry
        .locator
    else {
      throw ArchiveReadError.corrupt("not a zip entry")
    }
    guard entry.isExtractable, let compression = Method(rawValue: method) else {
      throw ArchiveReadError.unsupportedEntry("compression method \(method)")
    }
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    let dataOffset = try Self.dataOffset(
      handle, localHeaderOffset: headerOffset, fileSize: fileSize)
    guard compressedSize <= fileSize - dataOffset else { throw ArchiveReadError.truncated }

    var input = BoundedReader(handle: handle, offset: dataOffset, length: compressedSize)
    var decryptor: Decryptor?
    if entry.isEncrypted {
      guard let password else { throw ArchiveReadError.passwordRequired }
      decryptor = try Self.makeDecryptor(
        flags: flags, crc: crc, entry: entry, password: password, input: &input, handle: handle)
    }
    do {
      let sink = try Self.makeSink(
        for: entry, compression: compression, compressedSize: compressedSize,
        destination: destination, allowsWrapping: allowsWrappedSizes, reserve: reserve)
      try Self.write(
        compression, from: input, decryptor: decryptor, crc: crc, into: sink, progress: progress)
    } catch {
      // A file of the right size left behind would pass for an extracted one later.
      try? FileManager.default.removeItem(at: destination)
      // ZipCrypto's header check is a single byte: about one wrong password in
      // 256 passes it and only the data shows the mistake (CRC, size, deflate).
      if decryptor is ZipCryptoDecryptor, Self.isGarbledData(error) {
        throw ArchiveReadError.wrongPassword
      }
      throw error
    }
  }

  /// What decrypting with the wrong key looks like once the data is read.
  static func isGarbledData(_ error: Error) -> Bool {
    if case ArchiveReadError.integrity = error { return true }
    return error is FilterError
  }

  /// A deflate entry may be larger than it says by whole multiples of 4 GB
  /// (ZipReader+Wrapped); deflate never expands more than `maxDeflateRatio`
  /// times, which keeps a cap a lying header cannot pass. AES needs its exact
  /// length, so it never wraps.
  private static func makeSink(
    for entry: ArchiveEntry, compression: Method, compressedSize: UInt64, destination: URL,
    allowsWrapping: Bool, reserve: StartupDiskReserve
  ) throws -> ExtractionSink {
    guard allowsWrapping, compression == .deflate, entry.aesStrength == nil else {
      return try ExtractionSink(destination: destination, declaredSize: entry.size)
    }
    let (bound, overflow) = Int64(clamping: compressedSize).multipliedReportingOverflow(
      by: maxDeflateRatio)
    return try ExtractionSink(
      destination: destination, declaredSize: entry.size,
      wrappingEvery: Int64(wrapModulus), upTo: overflow ? .max : bound, reserve: reserve)
  }

  private static func write(
    _ compression: Method, from input: BoundedReader, decryptor: Decryptor?, crc: UInt32,
    into sink: ExtractionSink, progress: (Int64) -> Void
  ) throws {
    var input = input
    var decryptor = decryptor
    var sink = sink
    var checksum = CRC32()
    func consume(_ chunk: Data) throws {
      checksum.update(chunk)
      try sink.write(chunk)
      progress(Int64(chunk.count))
    }
    switch compression {
    case .stored:
      while let chunk = try input.next() {
        try Task.checkCancellation()
        try consume(decryptor?.decrypt(chunk) ?? chunk)
      }
    case .deflate:
      var reader = input
      let filter = try InputFilter(.decompress, using: .zlib) { (length: Int) -> Data? in
        guard let chunk = try reader.next(min(length, BoundedReader.chunk)) else { return nil }
        return decryptor?.decrypt(chunk) ?? chunk
      }
      while let piece = try filter.readData(ofLength: BoundedReader.chunk), !piece.isEmpty {
        try Task.checkCancellation()
        try consume(piece)
      }
    case .aes:
      throw ArchiveReadError.unsupportedEntry("AES wrapper without a method")
    }
    try sink.closeCheckingSize()
    if let decryptor, !(try decryptor.finishAndAuthenticate()) {
      throw ArchiveReadError.integrity("AES authentication failed")
    }
    if decryptor?.verifiesCRC ?? true, checksum.value != crc {
      throw ArchiveReadError.integrity("CRC mismatch")
    }
  }

  /// The local header repeats the name and extra fields with their own lengths.
  /// The result is at most `fileSize`, so callers may subtract it from `fileSize`.
  static func dataOffset(_ handle: FileHandle, localHeaderOffset: UInt64, fileSize: UInt64) throws
    -> UInt64
  {
    guard localHeaderOffset < fileSize else { throw ArchiveReadError.truncated }
    try handle.seek(toOffset: localHeaderOffset)
    guard let header = try handle.read(upToCount: 30), header.count == 30 else {
      throw ArchiveReadError.truncated
    }
    var cursor = ByteCursor(header)
    guard try cursor.u32() == Signature.localFileHeader else {
      throw ArchiveReadError.corrupt("bad local header")
    }
    _ = try cursor.bytes(22)
    let headerLength = 30 + UInt64(try cursor.u16()) + UInt64(try cursor.u16())
    guard headerLength <= fileSize - localHeaderOffset else { throw ArchiveReadError.truncated }
    return localHeaderOffset + headerLength
  }

  private static func makeDecryptor(
    flags: UInt16, crc: UInt32, entry: ArchiveEntry, password: String,
    input: inout BoundedReader, handle: FileHandle
  ) throws -> Decryptor {
    guard case .zip(_, _, _, _, _, let dosTime) = entry.locator else {
      throw ArchiveReadError.corrupt("not a zip entry")
    }
    if let aes = try ZipAESDecryptor.forAESEntry(entry: entry, password: password, input: &input) {
      return aes
    }
    // ZipCrypto: 12-byte header; its last byte must match the CRC's high byte
    // (or the DOS time's high byte when a data descriptor is used).
    let header = try input.next(12) ?? Data()
    guard header.count == 12 else { throw ArchiveReadError.truncated }
    var traditional = ZipCryptoDecryptor(password: password)
    let decoded = traditional.decrypt(header)
    guard decoded[11] == zipCryptoCheckByte(flags: flags, crc: crc, dosTime: dosTime) else {
      throw ArchiveReadError.wrongPassword
    }
    return traditional
  }

  /// The header's raw DOS time, never one rebuilt from a `Date`: a DST gap or
  /// an odd seconds field would change the byte and call the right password wrong.
  static func zipCryptoCheckByte(flags: UInt16, crc: UInt32, dosTime: UInt16) -> UInt8 {
    (flags & 0x0008) != 0 ? UInt8(dosTime >> 8) : UInt8((crc >> 24) & 0xFF)
  }
}
