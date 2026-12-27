import Foundation

/// A gzip or xz file decompressed front to back. Both formats allow several
/// complete streams one after another (`cat a.gz b.gz`), and their contents
/// join into one: a decoder that stops at the first end loses the rest
/// without a word.
///
/// `strict` is for a caller that will write the content again and drop the
/// original: the file must be whole, with the checksums it carries, and
/// nothing after its last stream. A reader that only shows the content
/// takes what decodes.
final class CompressedStream {
  enum Container {
    case gzip, xz

    /// What every stream of the format begins with.
    fileprivate var magic: [UInt8] {
      switch self {
      case .gzip: return [0x1F, 0x8B]
      case .xz: return [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
      }
    }
  }

  /// One read from the file, and one piece of output. A gzip header with its
  /// optional fields must fit.
  static let chunk = 64 * 1_024
  /// gzip ends each stream with a CRC-32 and the size, four bytes each.
  private static let gzipTrailer = 8

  private let handle: FileHandle
  private let container: Container
  private let strict: Bool
  private let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: CompressedStream.chunk)

  /// Read from the file; `input[used...]` is not used yet.
  private var input: [UInt8] = []
  private var used = 0
  private var fileEnded = false
  /// Of the open stream; nil after the last one.
  private var decoder: (any StreamDecoder)?
  private var checksum = CRC32()
  private var length: UInt64 = 0

  init(url: URL, container: Container, strict: Bool) throws {
    handle = try FileHandle(forReadingFrom: url)
    self.container = container
    self.strict = strict
    try openStream()
  }

  deinit { output.deallocate() }

  /// The next piece of the content; nil at its end.
  func next() throws -> Data? {
    while let decoder {
      try refillIfEmpty()
      let wasEmpty = unused == 0
      let step = input.withUnsafeBufferPointer { bytes in
        decoder.step(
          UnsafeBufferPointer(rebasing: bytes[used...]), into: output, inputEnds: fileEnded)
      }
      used += step.consumed
      let piece = Data(output[..<step.produced])
      if container == .gzip {
        checksum.update(piece)
        length += UInt64(step.produced)
      }
      switch step.status {
      case .ended:
        try endStream()
      case .going:
        // No more input, and nothing came out: the stream was cut short.
        if wasEmpty, step.produced == 0 { throw ArchiveReadError.truncated }
      case .damaged:
        throw ArchiveReadError.corrupt("damaged compressed data")
      }
      if step.produced > 0 { return piece }
    }
    return nil
  }

  // MARK: Streams

  private func openStream() throws {
    switch container {
    case .gzip:  // the frame around the deflate data is read here
      let head = Data(try peek(Self.chunk))
      used += try GzipHeader.length(head)
      decoder = try DeflateDecoder()
    case .xz:
      decoder = try XZDecoder()
    }
    checksum = CRC32()
    length = 0
  }

  /// Checks the stream that ended, then opens the next one or finds the end.
  private func endStream() throws {
    decoder = nil
    if container == .gzip { try readGzipTrailer() }
    try skipZeros()
    let ahead = try peek(container.magic.count)
    if ahead == container.magic {
      try openStream()
      return
    }
    guard ahead.isEmpty || !strict else {
      throw ArchiveReadError.corrupt("data after the end of the compressed stream")
    }
  }

  /// The checksum and the size of what came out, right after the data.
  private func readGzipTrailer() throws {
    let trailer = try peek(Self.gzipTrailer)
    used += trailer.count
    let expected =
      Self.littleEndian(checksum.value)
      + Self.littleEndian(UInt32(truncatingIfNeeded: length))
    guard trailer == expected || !strict else { throw ArchiveReadError.integrity("gzip checksum") }
  }

  private static func littleEndian(_ value: UInt32) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
  }

  /// Tapes and some writers fill the file up with zeros.
  private func skipZeros() throws {
    while true {
      try refillIfEmpty()
      while used < input.count, input[used] == 0 { used += 1 }
      if unused > 0 || fileEnded { return }
    }
  }

  // MARK: Input

  private var unused: Int { input.count - used }

  /// The next `count` bytes without using them; fewer only at the end of the file.
  private func peek(_ count: Int) throws -> [UInt8] {
    while unused < count, !fileEnded { try refill() }
    return Array(input[used..<min(input.count, used + count)])
  }

  private func refillIfEmpty() throws {
    while unused == 0, !fileEnded { try refill() }
  }

  private func refill() throws {
    input.removeFirst(used)
    used = 0
    let more = try handle.readPiece(Self.chunk) ?? Data()
    if more.isEmpty { fileEnded = true }
    input.append(contentsOf: more)
  }
}

/// RFC 1952: 10 fixed bytes, then optional extra, name, comment, header CRC.
enum GzipHeader {
  static func length(_ head: Data) throws -> Int {
    guard head.count >= 10, head[0] == 0x1F, head[1] == 0x8B else {
      throw ArchiveReadError.corrupt("not a gzip stream")
    }
    let flags = head[3]
    var offset = 10
    func require(_ n: Int) throws {
      if offset + n > head.count { throw ArchiveReadError.truncated }
    }
    if flags & 0x04 != 0 {
      try require(2)
      let extraLength = Int(head[offset]) | Int(head[offset + 1]) << 8
      offset += 2 + extraLength
    }
    for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {  // zero-terminated name, comment
      while true {
        try require(1)
        let byte = head[offset]
        offset += 1
        if byte == 0 { break }
      }
    }
    if flags & 0x02 != 0 { offset += 2 }
    try require(0)
    return offset
  }
}
