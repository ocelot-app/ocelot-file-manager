import Foundation

/// The Model Context Protocol server of `ocelot-mcp`: JSON-RPC 2.0 messages
/// in, answers out. It knows the protocol and the tools; reaching the app is
/// `call`'s job (an Apple Event in the helper, a stub in tests).
public struct MCPServer {
  public typealias Call = (AutomationRequest) -> AutomationEvent.Reply

  private let call: Call
  private let appVersion: String

  public init(appVersion: String, call: @escaping Call) {
    self.appVersion = appVersion
    self.call = call
  }

  /// Protocol versions this server speaks, newest first. A client asking for
  /// another one gets the newest and decides whether to go on.
  public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

  // MARK: Messages

  /// The answer to one line, or nil for a notification (which gets none).
  public func handle(_ line: Data) -> Data? {
    guard !JSONValue.nestsDeeper(than: JSONValue.maxDepth, line),
      let message = try? JSONDecoder().decode(JSONValue.self, from: line)
    else { return Self.encode(error: .parseError, id: .null) }
    guard case .object(let fields) = message, fields["jsonrpc"] == .string("2.0"),
      let method = fields["method"]?.stringValue
    else { return Self.encode(error: .invalidRequest, id: Self.validID(in: message)) }
    guard let id = fields["id"] else { return nil }
    guard Self.isValidID(id) else { return Self.encode(error: .invalidRequest, id: .null) }
    switch respond(to: method, params: fields["params"]) {
    case .success(let result): return Self.encode(result: result, id: id)
    case .failure(let error): return Self.encode(error: error, id: id)
    }
  }

  /// The answer to a line the reader threw away for its size; its id is lost with it.
  public static var oversizedRequestAnswer: Data {
    encode(error: .requestTooLarge, id: .null)
  }

  private func respond(to method: String, params: JSONValue?) -> Result<JSONValue, RPCFailure> {
    switch method {
    case "initialize": return .success(initializeResult(params))
    case "ping": return .success(.object([:]))
    case "tools/list": return .success(.object(["tools": .array(MCPToolCatalog.tools)]))
    case "tools/call": return callTool(params)
    default: return .failure(.methodNotFound)
    }
  }

  private func initializeResult(_ params: JSONValue?) -> JSONValue {
    let requested = params?["protocolVersion"]?.stringValue ?? ""
    let version =
      Self.protocolVersions.contains(requested) ? requested : Self.protocolVersions[0]
    return .object([
      "protocolVersion": .string(version),
      "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
      "serverInfo": .object([
        "name": .string("ocelot"), "title": .string(AppIdentity.fullName),
        "version": .string(appVersion),
      ]),
      "instructions": .string(MCPToolCatalog.instructions),
    ])
  }

  /// Bad arguments and the app's failures are tool results with `isError`,
  /// so the model reads what went wrong; an unknown tool is a protocol error.
  private func callTool(_ params: JSONValue?) -> Result<JSONValue, RPCFailure> {
    guard let name = params?["name"]?.stringValue else { return .failure(.invalidParams) }
    let request: AutomationRequest
    do {
      request = try AutomationRequest.parse(tool: name, arguments: params?["arguments"])
    } catch AutomationInputError.unknownTool {
      return .failure(.unknownTool)
    } catch {
      return .success(Self.toolResult(text: Self.message(of: error), isError: true))
    }
    switch call(request) {
    case .success(let result):
      return .success(Self.toolResult(text: Self.prettyText(result), isError: false))
    case .failure(let message):
      return .success(Self.toolResult(text: message, isError: true))
    }
  }

  // MARK: Encoding

  private static func toolResult(text: String, isError: Bool) -> JSONValue {
    .object([
      "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
      "isError": .bool(isError),
    ])
  }

  private static func prettyText(_ value: JSONValue) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8)
    else { return "{}" }
    return text
  }

  private static func message(of error: Error) -> String {
    (error as? AutomationInputError)?.message ?? "Invalid arguments."
  }

  private static func encode(result: JSONValue, id: JSONValue) -> Data {
    line(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
  }

  private static func encode(error: RPCFailure, id: JSONValue) -> Data {
    let body: JSONValue = .object([
      "code": .number(Double(error.code)), "message": .string(error.message),
    ])
    return line(.object(["jsonrpc": .string("2.0"), "id": id, "error": body]))
  }

  /// One message per line: JSONEncoder never writes a raw newline.
  private static func line(_ value: JSONValue) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var data = (try? encoder.encode(value)) ?? Data("{}".utf8)
    data.append(UInt8(ascii: "\n"))
    return data
  }

  /// JSON-RPC ids are strings or integers.
  private static func isValidID(_ id: JSONValue) -> Bool {
    switch id {
    case .string(let text): return text.utf8.count <= AutomationLimits.maxNameEcho
    case .number: return id.intValue != nil
    default: return false
    }
  }

  /// The id of a request that is malformed otherwise, so the client can match the error.
  private static func validID(in message: JSONValue) -> JSONValue {
    guard let id = message["id"], isValidID(id) else { return .null }
    return id
  }
}

/// JSON-RPC's own error codes, and the one MCP adds for unknown tools.
enum RPCFailure: Error {
  case parseError, invalidRequest, methodNotFound, invalidParams, unknownTool, requestTooLarge

  var code: Int {
    switch self {
    case .parseError: return -32_700
    case .invalidRequest, .requestTooLarge: return -32_600
    case .methodNotFound: return -32_601
    case .invalidParams, .unknownTool: return -32_602
    }
  }

  var message: String {
    switch self {
    case .parseError: return "Parse error: not a JSON message."
    case .invalidRequest: return "Invalid request."
    case .methodNotFound: return "Method not found."
    case .invalidParams: return "Invalid params."
    case .unknownTool: return "Unknown tool."
    case .requestTooLarge:
      return "Request too large: at most \(AutomationLimits.maxRequestBytes) bytes per message."
    }
  }
}
