import Foundation

/// The stdio transport of the Model Context Protocol: one JSON message per
/// line. Bytes arrive in chunks of any size; this cuts them into lines and
/// refuses a line longer than `maxLineBytes` without keeping it (a client
/// that never sends a newline must not grow the buffer without end).
public struct MCPLineReader: Sendable {
  public enum Line: Equatable, Sendable {
    case message(Data)
    /// A line over the limit, already thrown away up to its newline.
    case oversized
  }

  private let maxLineBytes: Int
  private var buffer = Data()
  /// Inside an oversized line: bytes are dropped until its newline.
  private var discarding = false

  public init(maxLineBytes: Int = AutomationLimits.maxRequestBytes) {
    self.maxLineBytes = maxLineBytes
  }

  public mutating func append(_ chunk: Data) -> [Line] {
    var lines: [Line] = []
    var rest = chunk[...]
    while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
      lines += finish(rest[rest.startIndex..<newline])
      rest = rest[rest.index(after: newline)...]
    }
    keep(rest)
    if !discarding, buffer.count > maxLineBytes {
      buffer = Data()
      discarding = true
      lines.append(.oversized)
    }
    return lines
  }

  /// The end of one line: what was buffered plus `tail`. Blank lines are skipped.
  private mutating func finish(_ tail: Data.SubSequence) -> [Line] {
    if discarding {
      discarding = false
      return []
    }
    guard buffer.count + tail.count <= maxLineBytes else {
      buffer = Data()
      return [.oversized]
    }
    var line = buffer
    line.append(contentsOf: tail)
    buffer = Data()
    if line.last == UInt8(ascii: "\r") { line.removeLast() }
    return line.allSatisfy(Self.isBlank) ? [] : [.message(line)]
  }

  private mutating func keep(_ rest: Data.SubSequence) {
    guard !discarding else { return }
    buffer.append(contentsOf: rest)
  }

  private static func isBlank(_ byte: UInt8) -> Bool {
    byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r")
  }
}
