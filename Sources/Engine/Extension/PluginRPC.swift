import Foundation

/// One JSON-RPC message in either direction. Requests carry `id` + `method`;
/// notifications carry `method` only; responses carry `id` + `result`/`error`.
public enum RPCMessage: Equatable, Sendable {
  case request(id: Int, method: String, params: JSONValue)
  case notification(method: String, params: JSONValue)
  case response(id: Int, result: JSONValue?, error: String?)

  public func encoded() throws -> Data {
    var object: [String: JSONValue] = [:]
    switch self {
    case .request(let id, let method, let params):
      object = ["id": .number(Double(id)), "method": .string(method), "params": params]
    case .notification(let method, let params):
      object = ["method": .string(method), "params": params]
    case .response(let id, let result, let error):
      object = ["id": .number(Double(id)), "result": result ?? .null]
      if let error { object["error"] = .string(error) }
    }
    return try JSONEncoder().encode(JSONValue.object(object))
  }

  public static func decode(_ data: Data) throws -> RPCMessage {
    // The Codable decoder recurses once per level on the plugin queue's
    // stack; a hostile frame nests deep enough to overflow it.
    guard !JSONValue.nestsDeeper(than: JSONValue.maxDepth, data) else {
      throw RPCError.malformed("nested deeper than \(JSONValue.maxDepth) levels")
    }
    let value = try JSONDecoder().decode(JSONValue.self, from: data)
    guard case .object(let object) = value else {
      throw RPCError.malformed("message is not an object")
    }
    let id = object["id"]?.intValue
    if let method = object["method"]?.stringValue {
      let params = object["params"] ?? .null
      if let id { return .request(id: id, method: method, params: params) }
      return .notification(method: method, params: params)
    }
    guard let id else { throw RPCError.malformed("response without id") }
    let error = object["error"]?.stringValue
    let result = object["result"].flatMap { $0 == .null ? nil : $0 }
    return .response(id: id, result: result, error: error)
  }
}

public enum RPCError: Error, Equatable, Sendable {
  case malformed(String)
  case transportClosed
  case remote(String)
}

/// LSP-style framing: `Content-Length: N\r\n\r\n<body>`.
public enum RPCFraming {
  public static let headerPrefix = "Content-Length:"

  public static func frame(_ body: Data) -> Data {
    var data = Data("\(headerPrefix) \(body.count)\r\n\r\n".utf8)
    data.append(body)
    return data
  }

  public static func frame(_ message: RPCMessage) throws -> Data { frame(try message.encoded()) }
}

/// Incremental parser: feed arbitrary chunks, get complete bodies. Garbage
/// before a header is skipped (resync); a header without a valid length is
/// dropped; a body longer than `maxBodyLength` is treated as junk so a plugin
/// cannot make the host buffer without bound.
public struct RPCFrameParser: Sendable {
  public static let maxBodyLength = 16 * 1_024 * 1_024

  private var buffer = Data()
  public private(set) var droppedBytes = 0

  public init() {}

  public mutating func append(_ chunk: Data) -> [Data] {
    buffer.append(chunk)
    var bodies: [Data] = []
    while let body = nextBody() { bodies.append(body) }
    discardOversizedBuffer()
    return bodies
  }

  /// A pending (headerless) buffer larger than any legal frame is garbage.
  private mutating func discardOversizedBuffer() {
    let limit = Self.maxBodyLength + 64  // header allowance
    guard buffer.count > limit else { return }
    droppedBytes += buffer.count
    buffer.removeAll()
  }

  /// A loop, not recursion: a plugin can send thousands of junk headers in one
  /// chunk, and each would be a stack frame on the plugin's (small) queue stack.
  private mutating func nextBody() -> Data? {
    let separator = Data("\r\n\r\n".utf8)
    while let headerEnd = buffer.range(of: separator) {
      let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
      let header = String(decoding: headerData, as: UTF8.self)
      guard let length = Self.contentLength(in: header) else {
        droppedBytes += headerEnd.upperBound - buffer.startIndex
        buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)  // junk header → resync
        continue
      }
      let bodyStart = headerEnd.upperBound
      // wait for more
      guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return nil }
      let body = Data(buffer[bodyStart..<bodyStart + length])
      buffer.removeSubrange(buffer.startIndex..<bodyStart + length)
      return body
    }
    resyncIfJunk()
    return nil
  }

  /// Drop bytes before the first "Content-Length:" so a stray banner cannot wedge the stream.
  private mutating func resyncIfJunk() {
    let prefix = Data(RPCFraming.headerPrefix.utf8)
    if let range = buffer.range(of: prefix), range.lowerBound > buffer.startIndex {
      droppedBytes += range.lowerBound - buffer.startIndex
      buffer.removeSubrange(buffer.startIndex..<range.lowerBound)
    } else if buffer.range(of: prefix) == nil, buffer.count > prefix.count {
      droppedBytes += buffer.count - prefix.count
      buffer = buffer.suffix(prefix.count)  // keep a possible partial header
    }
  }

  static func contentLength(in header: String) -> Int? {
    for line in header.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed.lowercased().hasPrefix(RPCFraming.headerPrefix.lowercased()) else { continue }
      let value = trimmed.dropFirst(RPCFraming.headerPrefix.count).trimmingCharacters(
        in: .whitespaces)
      if let length = Int(value), (0...maxBodyLength).contains(length) { return length }
    }
    return nil
  }
}

/// Method names and typed params of the host API over RPC (PLUGINS.md §9: same
/// Codable types as the JS surface, so the two transports cannot drift).
public enum RPCMethod {
  public static let initialize = "initialize"
  public static let execute = "execute"
  public static let columnValues = "columnValues"
  public static let shutdown = "shutdown"
  public static let notify = "notify"  // plugin → host
  public static let log = "log"  // plugin → host
  public static let invalidateColumn = "invalidateColumn"  // plugin → host

  public struct InitializeParams: Codable, Sendable {
    public var hostAPIVersion: String
    public var grantedPermissions: [String]
    public init(hostAPIVersion: String, grantedPermissions: [String]) {
      self.hostAPIVersion = hostAPIVersion
      self.grantedPermissions = grantedPermissions
    }
  }
  public struct ExecuteParams: Codable, Sendable {
    public var command: String
    public var context: CommandContext
    public init(command: String, context: CommandContext) {
      self.command = command
      self.context = context
    }
  }
  public struct ColumnValuesParams: Codable, Sendable {
    public var column: String
    public var paths: [String]
    public var context: CommandContext
    public init(column: String, paths: [String], context: CommandContext) {
      self.column = column
      self.paths = paths
      self.context = context
    }
  }
  public struct NotifyParams: Codable, Sendable {
    public var title: String
    public var body: String
    /// "warning" or "info"; absent or anything else is information.
    public var level: String?
    public init(title: String, body: String, level: String? = nil) {
      self.title = title
      self.body = body
      self.level = level
    }
  }
  public struct InvalidateColumnParams: Codable, Sendable {
    public var column: String
    /// Nil = every path of that column.
    public var paths: [String]?
    public init(column: String, paths: [String]?) {
      self.column = column
      self.paths = paths
    }
  }

  public struct LogParams: Codable, Sendable {
    public var level: String
    public var message: String
    public init(level: String, message: String) {
      self.level = level
      self.message = message
    }
  }
}
