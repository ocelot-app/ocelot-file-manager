import Foundation

/// The private Apple Event between the `ocelot-mcp` helper and the app. It is
/// in no dictionary, so no script names it; it exists because macOS asks the
/// user, once per client, whether that client may control Ocelot (Automation
/// consent), which a socket would never ask. One event per tool call: the
/// request and the answer are a JSON object each, in the direct parameter.
public enum AutomationEvent {
  public static let eventClass = FourCharCode(code: "OcMp")
  public static let eventID = FourCharCode(code: "tool")
  /// Bumped when the payload changes incompatibly; the app refuses others.
  public static let version = 1

  // MARK: Request

  public static func requestDescriptor(
    _ request: AutomationRequest, target: NSAppleEventDescriptor
  ) throws -> NSAppleEventDescriptor {
    let event = NSAppleEventDescriptor(
      eventClass: eventClass, eventID: eventID, targetDescriptor: target,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    let payload: JSONValue = .object([
      "v": .number(Double(version)), "tool": .string(request.tool.rawValue),
      "arguments": request.arguments,
    ])
    event.setParam(try text(payload), forKeyword: keyDirectObject)
    return event
  }

  /// The app's side: the payload of an event any consented sender may have built.
  public static func request(from event: NSAppleEventDescriptor) throws -> AutomationRequest {
    let payload = try json(event.paramDescriptor(forKeyword: keyDirectObject))
    guard payload["v"]?.intValue == version else {
      throw AutomationInputError.invalid("this helper does not match the app's version")
    }
    guard let tool = payload["tool"]?.stringValue else {
      throw AutomationInputError.invalid("no tool named")
    }
    return try AutomationRequest.parse(tool: tool, arguments: payload["arguments"])
  }

  // MARK: Reply

  public enum Reply: Equatable, Sendable {
    case success(JSONValue)
    /// A message for the client: what went wrong, in plain words.
    case failure(String)
  }

  public static func fill(_ reply: NSAppleEventDescriptor, with outcome: Reply) {
    let payload: JSONValue
    switch outcome {
    case .success(let result): payload = .object(["ok": .bool(true), "result": result])
    case .failure(let message): payload = .object(["ok": .bool(false), "error": .string(message)])
    }
    do {
      reply.setParam(try text(payload), forKeyword: keyDirectObject)
    } catch {
      let fallback: JSONValue = .object([
        "ok": .bool(false), "error": .string("The answer was too large to send."),
      ])
      if let small = try? text(fallback) { reply.setParam(small, forKeyword: keyDirectObject) }
    }
  }

  public static func reply(from descriptor: NSAppleEventDescriptor) throws -> Reply {
    let payload = try json(descriptor.paramDescriptor(forKeyword: keyDirectObject))
    if payload["ok"] == .bool(true), let result = payload["result"] { return .success(result) }
    return .failure(payload["error"]?.stringValue ?? "Ocelot File Manager gave no answer.")
  }

  // MARK: JSON text

  static func text(_ value: JSONValue) throws -> NSAppleEventDescriptor {
    let data = try JSONEncoder().encode(value)
    guard data.count <= AutomationLimits.maxReplyBytes,
      let string = String(data: data, encoding: .utf8)
    else { throw AutomationInputError.invalid("the message is too large") }
    return NSAppleEventDescriptor(string: string)
  }

  static func json(_ descriptor: NSAppleEventDescriptor?) throws -> JSONValue {
    guard let string = descriptor?.stringValue else {
      throw AutomationInputError.invalid("the message carries no text")
    }
    let data = Data(string.utf8)
    guard data.count <= AutomationLimits.maxRequestBytes,
      !JSONValue.nestsDeeper(than: JSONValue.maxDepth, data),
      let value = try? JSONDecoder().decode(JSONValue.self, from: data), case .object = value
    else { throw AutomationInputError.invalid("the message is not a JSON object") }
    return value
  }
}

extension FourCharCode {
  /// "OcMp" → its code, as an sdef writes it. Longer strings use the first four bytes.
  public init(code: String) {
    self = code.utf8.prefix(4).reduce(0) { ($0 << 8) | FourCharCode($1) }
  }
}
