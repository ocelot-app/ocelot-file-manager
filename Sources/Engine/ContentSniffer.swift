import Foundation
import UniformTypeIdentifiers

/// Settles the one extension macOS types the same whatever is inside:
/// `.ts` is always "MPEG-2 transport stream" to the system, but in a source
/// folder it is TypeScript. Read at listing time (off the main actor), only
/// for `.ts` files, only their first packets.
public enum ContentSniffer {
  /// MPEG-TS packets are 188 bytes, each starting with this sync byte.
  static let packetSize = 188
  static let syncByte: UInt8 = 0x47
  /// Three packets: one sync byte by chance (a source file starting with
  /// "G") must not be mistaken for a video.
  static let packetsChecked = 3

  /// The type to use instead of the system's, or nil to keep it.
  public static func correctedType(for url: URL, systemType: String?) -> String? {
    guard url.pathExtension.lowercased() == "ts",
      systemType == UTType.mpeg2TransportStream.identifier
    else { return nil }
    // A dataless file (iCloud or another cloud provider evicted it) would be
    // downloaded by reading its head: the system's type stays then.
    guard !DuplicateScanner.isDataless(url) else { return nil }
    guard let head = readHead(url), !isTransportStream(head) else { return nil }
    return typeScriptIdentifier
  }

  static func isTransportStream(_ head: Data) -> Bool {
    let needed = packetSize * (packetsChecked - 1) + 1
    guard head.count >= needed else { return false }  // a video is never smaller than its packets
    return (0..<packetsChecked).allSatisfy { packet in
      head[head.startIndex + packet * packetSize] == syncByte
    }
  }

  /// TypeScript's own type when an editor declared it, otherwise generic source code.
  static var typeScriptIdentifier: String {
    UTType("com.microsoft.typescript")?.identifier ?? UTType.sourceCode.identifier
  }

  private static func readHead(_ url: URL) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    return try? handle.read(upToCount: packetSize * (packetsChecked - 1) + 1)
  }
}
