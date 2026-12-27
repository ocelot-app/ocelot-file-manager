import Compression
import Foundation
import zlib

/// One compressed stream being decoded, piece by piece.
protocol StreamDecoder: AnyObject {
  /// Decodes what it can of `input` into `output`. `inputEnds`: the file has
  /// nothing after `input`.
  func step(
    _ input: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>,
    inputEnds: Bool
  ) -> StreamStep
}

struct StreamStep {
  enum Status {
    case going, ended, damaged
  }

  let status: Status
  /// Bytes taken from the input: at the end of a stream, exactly those of the stream.
  let consumed: Int
  let produced: Int
}

/// The deflate data inside a gzip frame, by the system's zlib. Apple's own
/// `Compression` decodes it too, but takes input past the end of a stream
/// without saying so. The checksum and the next stream stand right there,
/// and a search for them can be led astray by bytes made to look alike.
final class DeflateDecoder: StreamDecoder {
  /// Raw deflate, no frame of zlib's own: how `inflateInit2` reads a negative size.
  private static let rawWindow = -MAX_WBITS
  /// zlib keeps the address of its stream and refuses one that moved.
  private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)

  init() throws {
    stream.initialize(to: z_stream())
    let status = inflateInit2_(
      stream, Self.rawWindow, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard status == Z_OK else {
      stream.deallocate()
      throw ArchiveReadError.corrupt("no decoder")
    }
  }

  deinit {
    inflateEnd(stream)
    stream.deallocate()
  }

  func step(
    _ input: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>,
    inputEnds: Bool
  ) -> StreamStep {
    // zlib counts in 32 bits; more input than that waits for the next step.
    let offered = uInt(clamping: input.count)
    let room = uInt(clamping: output.count)
    stream.pointee.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
    stream.pointee.avail_in = offered
    stream.pointee.next_out = output.baseAddress
    stream.pointee.avail_out = room
    let status: StreamStep.Status
    switch inflate(stream, Z_NO_FLUSH) {
    case Z_STREAM_END: status = .ended
    case Z_OK, Z_BUF_ERROR: status = .going  // Z_BUF_ERROR: it needs more input
    default: status = .damaged
    }
    return StreamStep(
      status: status, consumed: Int(offered - stream.pointee.avail_in),
      produced: Int(room - stream.pointee.avail_out))
  }
}

/// An xz stream by Apple's `Compression`, which reads its frame and checks
/// its checksums.
final class XZDecoder: StreamDecoder {
  private let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)

  init() throws {
    guard
      compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA)
        == COMPRESSION_STATUS_OK
    else {
      stream.deallocate()
      throw ArchiveReadError.corrupt("no decoder")
    }
  }

  deinit {
    compression_stream_destroy(stream)
    stream.deallocate()
  }

  func step(
    _ input: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>,
    inputEnds: Bool
  ) -> StreamStep {
    guard let room = output.baseAddress else {
      return StreamStep(status: .damaged, consumed: 0, produced: 0)
    }
    // An empty input has no address; the decoder then gets one it never reads.
    stream.pointee.src_ptr = input.baseAddress ?? UnsafePointer(room)
    stream.pointee.src_size = input.count
    stream.pointee.dst_ptr = room
    stream.pointee.dst_size = output.count
    let status: StreamStep.Status
    switch compression_stream_process(
      stream, inputEnds ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
    {
    case COMPRESSION_STATUS_END: status = .ended
    case COMPRESSION_STATUS_OK: status = .going
    default: status = .damaged
    }
    return StreamStep(
      status: status, consumed: input.count - stream.pointee.src_size,
      produced: output.count - stream.pointee.dst_size)
  }
}
