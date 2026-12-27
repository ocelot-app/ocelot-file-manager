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
    let data = try handle.readPiece(count) ?? Data()
    position += UInt64(data.count)
    return data
  }

  mutating func skip(_ count: Int) throws {
    try handle.seek(toOffset: position + UInt64(count))
    position += UInt64(count)
  }
}

/// The content of a gzip or xz file as it is decompressed.
struct DecompressingByteSource: ByteSource {
  static let chunk = CompressedStream.chunk

  private let stream: CompressedStream
  /// Decompressed; `buffer[handedOut...]` is not read yet.
  private var buffer = Data()
  private var handedOut = 0
  private var exhausted = false
  private(set) var position: UInt64 = 0

  /// `strict`: see `CompressedStream`.
  init(url: URL, container: CompressedStream.Container, strict: Bool = false) throws {
    stream = try CompressedStream(url: url, container: container, strict: strict)
  }

  mutating func read(_ count: Int) throws -> Data {
    try fill(upTo: count)
    let taken = Data(buffer[handedOut..<min(buffer.count, handedOut + count)])
    handedOut += taken.count
    position += UInt64(taken.count)
    return taken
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
    guard buffer.count - handedOut < count, !exhausted else { return }
    // A new value, not `removeFirst`: a slice keeps the bytes before it, and
    // the whole stream would stay in memory.
    buffer = Data(buffer[handedOut...])
    handedOut = 0
    while buffer.count < count, !exhausted {
      guard let piece = try stream.next() else {
        exhausted = true
        break
      }
      buffer.append(piece)
    }
  }
}
