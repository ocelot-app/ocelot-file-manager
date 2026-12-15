import Foundation

/// The client's bytes as they arrive. `FileHandle.read(upToCount:)` on a pipe
/// waits until the count is filled or the pipe closes, so a client that sends
/// one message and waits for the answer would wait for good.
public enum MCPInput {
  /// Bytes one read takes at most: any size works, MCPLineReader joins and cuts lines.
  public static let chunkSize = 65_536

  /// Whatever is there, as soon as there is at least one byte; nil at the
  /// end of the input or when reading fails.
  public static func nextChunk(from descriptor: Int32) -> Data? {
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    while true {
      let count = buffer.withUnsafeMutableBytes { bytes in
        read(descriptor, bytes.baseAddress, chunkSize)
      }
      if count > 0 { return Data(buffer[..<count]) }
      guard count < 0, errno == EINTR else { return nil }  // a signal: read again
    }
  }
}
