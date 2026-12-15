import Compression
import Foundation

/// Sequential bytes for the tar reader: a plain file or a decompressing stream
/// (gzip, xz) over one. `read` returns fewer bytes only at the end of the stream.
protocol ByteSource {
  mutating func read(_ count: Int) throws -> Data
  mutating func skip(_ count: Int) throws
  /// Bytes consumed so far (in the decompressed stream).
  var position: UInt64 { get }
}

struct FileByteSource: ByteSource {
  private let handle: FileHandle
  private(set) var position: UInt64 = 0

  init(url: URL) throws {
    handle = try FileHandle(forReadingFrom: url)
  }

  mutating func read(_ count: Int) throws -> Data {
    let data = try handle.read(upToCount: count) ?? Data()
    position += UInt64(data.count)
    return data
  }

  mutating func skip(_ count: Int) throws {
    try handle.seek(toOffset: position + UInt64(count))
    position += UInt64(count)
  }
}

/// Decompresses on the fly through Apple's `Compression`. `.zlib` is raw
/// deflate, so a gzip member's header and trailer are stripped first; `.lzma`
/// understands the xz container as is.
struct DecompressingByteSource: ByteSource {
  static let chunk = 64 * 1_024

  private let handle: FileHandle
  private var filter: InputFilter<Data>?
  private var buffer = Data()
  private var exhausted = false
  private(set) var position: UInt64 = 0

  init(url: URL, algorithm: Algorithm, skippingGzipHeader: Bool) throws {
    handle = try FileHandle(forReadingFrom: url)
    if skippingGzipHeader {
      let head = try handle.read(upToCount: 64 * 1_024) ?? Data()
      let headerLength = try Self.gzipHeaderLength(head)
      try handle.seek(toOffset: UInt64(headerLength))
    }
    let source = handle
    filter = try InputFilter(.decompress, using: algorithm) { (length: Int) -> Data? in
      try source.read(upToCount: length)
    }
  }

  mutating func read(_ count: Int) throws -> Data {
    try fill(upTo: count)
    let taken = buffer.prefix(count)
    buffer.removeFirst(taken.count)
    position += UInt64(taken.count)
    return Data(taken)
  }

  mutating func skip(_ count: Int) throws {
    var remaining = count
    while remaining > 0 {
      let data = try read(min(remaining, Self.chunk))
      if data.isEmpty { throw ArchiveReadError.truncated }
      remaining -= data.count
    }
  }

  private mutating func fill(upTo count: Int) throws {
    while buffer.count < count, !exhausted {
      guard let piece = try filter?.readData(ofLength: Self.chunk), !piece.isEmpty else {
        exhausted = true
        break
      }
      buffer.append(piece)
    }
  }

  /// RFC 1952: 10 fixed bytes, then optional extra, name, comment, header CRC.
  static func gzipHeaderLength(_ head: Data) throws -> Int {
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
