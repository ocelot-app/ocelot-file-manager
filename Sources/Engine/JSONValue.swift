import Foundation

/// Minimal JSON value so RPC envelopes stay Codable/Sendable/Equatable without
/// `Any`. Params and results travel as this; typed payloads convert through
/// `JSONValue(encoding:)` / `decode(_:)`.
public indirect enum JSONValue: Codable, Sendable, Equatable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let b = try? c.decode(Bool.self) {
      self = .bool(b)
    } else if let n = try? c.decode(Double.self) {
      self = .number(n)
    } else if let s = try? c.decode(String.self) {
      self = .string(s)
    } else if let a = try? c.decode([JSONValue].self) {
      self = .array(a)
    } else if let o = try? c.decode([String: JSONValue].self) {
      self = .object(o)
    } else {
      throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported JSON value")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let b): try c.encode(b)
    case .number(let n): try c.encode(n)
    case .string(let s): try c.encode(s)
    case .array(let a): try c.encode(a)
    case .object(let o): try c.encode(o)
    }
  }

  /// Any Encodable → JSONValue (via JSON bytes).
  public init<T: Encodable>(encoding value: T) throws {
    self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
  }

  public func decode<T: Decodable>(_ type: T.Type) throws -> T {
    try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
  }

  public subscript(key: String) -> JSONValue? {
    if case .object(let o) = self { return o[key] }
    return nil
  }
  public var stringValue: String? {
    if case .string(let text) = self { return text }
    return nil
  }

  /// Integral, finite numbers only. `Int(_: Double)` traps on 1e300 or NaN, and a
  /// plugin controls these bytes, so out-of-range values become nil (= malformed).
  public var intValue: Int? {
    guard case .number(let number) = self else { return nil }
    return Int(exactly: number)
  }

  /// No host-API payload nests deeper than a few levels; a frame that does is
  /// malformed, and each level is a stack frame of the recursive decoder.
  public static let maxDepth = 32
}

extension JSONValue {
  /// True when `data` opens more than `limit` arrays or objects inside one
  /// another. Brackets inside strings (escapes included) do not count.
  public static func nestsDeeper(than limit: Int, _ data: Data) -> Bool {
    var depth = 0
    var inString = false
    var escaped = false
    for byte in data {
      if inString {
        if escaped {
          escaped = false
        } else if byte == UInt8(ascii: "\\") {
          escaped = true
        } else if byte == UInt8(ascii: "\"") {
          inString = false
        }
        continue
      }
      switch byte {
      case UInt8(ascii: "\""): inString = true
      case UInt8(ascii: "["), UInt8(ascii: "{"):
        depth += 1
        if depth > limit { return true }
      case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
      default: break
      }
    }
    return false
  }
}
