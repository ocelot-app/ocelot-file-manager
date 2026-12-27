import Compression
import Foundation

/// A gzip or xz file decompressed front to back, through Apple's
/// `Compression`. Both formats allow several complete streams one after
/// another (`cat a.gz b.gz`), and their contents join into one: a decoder
/// that stops at the first end loses the rest without a word.
///
/// `strict` is for a caller that will write the content again and drop the
/// original: the file must be whole, with the checksums it carries, and
/// nothing after its last stream. A reader that only shows the content
/// takes what decodes.
final class CompressedStream {
  enum Container {
    case gzip, xz

    fileprivate var algorithm: compression_algorithm {
      switch self {
      case .gzip: return COMPRESSION_ZLIB  // raw deflate: the gzip frame is read here
      case .xz: return COMPRESSION_LZMA  // the xz frame and its checksums are the decoder's
      }
    }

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
  /// Input kept after it was used. The deflate decoder takes up to 64 KB
  /// past the end of a stream without saying so (measured), and what
  /// follows the end has to be read again: twice that is kept.
  private static let lookBack = 128 * 1_024

  private let handle: FileHandle
  private let container: Container
  private let strict: Bool
  private let output = UnsafeMutablePointer<UInt8>.allocate(capacity: CompressedStream.chunk)
  private let state = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)

  /// Read from the file; `input[used...]` is not used yet.
  private var input: [UInt8] = []
  private var used = 0
  /// Where the open stream's data begins in `input`; 0 once that is gone.
  private var streamStart = 0
  private var fileEnded = false
  /// A stream is open in `state`.
  private var isDecoding = false
  private var finished = false
  private var checksum = CRC32()
  private var length: UInt64 = 0

  init(url: URL, container: Container, strict: Bool) throws {
    handle = try FileHandle(forReadingFrom: url)
    self.container = container
    self.strict = strict
    try openStream()
  }

  deinit {
    closeStream()
    state.deallocate()
    output.deallocate()
  }

  /// The next piece of the content; nil at its end.
  func next() throws -> Data? {
    while !finished {
      try refillIfEmpty()
      let wasEmpty = unused == 0
      let (status, consumed, produced) = decode()
      used += consumed
      let piece = Data(bytes: output, count: produced)
      if container == .gzip {
        checksum.update(piece)
        length += UInt64(produced)
      }
      switch status {
      case COMPRESSION_STATUS_END:
        try endStream()
      case COMPRESSION_STATUS_OK:
        // No more input, and nothing came out: the stream was cut short.
        if wasEmpty, produced == 0 { throw ArchiveReadError.truncated }
      default:
        throw ArchiveReadError.corrupt("damaged compressed data")
      }
      if produced > 0 { return piece }
    }
    return nil
  }

  // MARK: Streams

  private func openStream() throws {
    if container == .gzip {
      let head = Data(try peek(Self.chunk))
      used += try GzipHeader.length(head)
    }
    streamStart = used
    guard
      compression_stream_init(state, COMPRESSION_STREAM_DECODE, container.algorithm)
        == COMPRESSION_STATUS_OK
    else { throw ArchiveReadError.corrupt("no decoder") }
    isDecoding = true
    checksum = CRC32()
    length = 0
  }

  private func closeStream() {
    if isDecoding { compression_stream_destroy(state) }
    isDecoding = false
  }

  /// Checks the stream that ended, then opens the next one or finds the end.
  private func endStream() throws {
    closeStream()
    if container == .gzip, try !moveToGzipEnd() {
      guard !strict else { throw ArchiveReadError.integrity("gzip checksum") }
      finished = true
      return
    }
    try skipZeros()
    let ahead = try peek(container.magic.count)
    if ahead == container.magic {
      try openStream()
      return
    }
    guard ahead.isEmpty || !strict else {
      throw ArchiveReadError.corrupt("data after the end of the compressed stream")
    }
    finished = true
  }

  /// Tapes and some writers fill the file up with zeros.
  private func skipZeros() throws {
    while true {
      try refillIfEmpty()
      while used < input.count, input[used] == 0 { used += 1 }
      if unused > 0 || fileEnded { return }
    }
  }

  /// Finds where the gzip stream that was just decoded ends, and goes
  /// there. Its trailer tells: the checksum and the length of what came
  /// out, both known by now, so the place found is also the proof that the
  /// stream is whole. False when there is no such place.
  private func moveToGzipEnd() throws -> Bool {
    // The trailer may reach into the part of the file not read yet.
    _ = try peek(Self.gzipTrailer)
    let trailer =
      Self.littleEndian(checksum.value)
      + Self.littleEndian(UInt32(truncatingIfNeeded: length))
    // The first match: another stream with the same content may follow.
    var place = length == 0 ? try emptyStreamEnd() : streamStart
    let last = min(used, input.count - Self.gzipTrailer)
    while place <= last {
      if input[place] == trailer[0], input[place..<(place + trailer.count)].elementsEqual(trailer) {
        used = place + trailer.count
        return true
      }
      if length == 0 { return false }
      place += 1
    }
    return false
  }

  private static func littleEndian(_ value: UInt32) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
  }

  /// The trailer of a stream with no content is eight zeros, and zeros are
  /// found anywhere. Such a stream is a few bytes long: decoded again one
  /// byte at a time, its end shows by itself.
  private func emptyStreamEnd() throws -> Int {
    guard
      compression_stream_init(state, COMPRESSION_STREAM_DECODE, container.algorithm)
        == COMPRESSION_STATUS_OK
    else { throw ArchiveReadError.corrupt("no decoder") }
    defer { compression_stream_destroy(state) }
    var place = streamStart
    while place < input.count {
      let status = input.withUnsafeBufferPointer { bytes in
        state.pointee.src_ptr = bytes.baseAddress.map { $0 + place } ?? UnsafePointer(output)
        state.pointee.src_size = 1
        state.pointee.dst_ptr = output
        state.pointee.dst_size = Self.chunk
        return compression_stream_process(state, 0)
      }
      place += 1
      if status == COMPRESSION_STATUS_END { return place }
      guard status == COMPRESSION_STATUS_OK else { break }
    }
    return input.count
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
    let dropped = max(0, used - Self.lookBack)
    input.removeFirst(dropped)
    used -= dropped
    streamStart = max(0, streamStart - dropped)
    let more = try handle.readPiece(Self.chunk) ?? Data()
    if more.isEmpty { fileEnded = true }
    input.append(contentsOf: more)
  }

  private func decode() -> (status: compression_status, consumed: Int, produced: Int) {
    input.withUnsafeBufferPointer { bytes in
      // An empty array has no address; the decoder then gets one it never reads.
      let start = bytes.baseAddress.map { $0 + used } ?? UnsafePointer(output)
      state.pointee.src_ptr = start
      state.pointee.src_size = unused
      state.pointee.dst_ptr = output
      state.pointee.dst_size = Self.chunk
      let flags = fileEnded ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
      let status = compression_stream_process(state, flags)
      return (status, unused - state.pointee.src_size, Self.chunk - state.pointee.dst_size)
    }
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
