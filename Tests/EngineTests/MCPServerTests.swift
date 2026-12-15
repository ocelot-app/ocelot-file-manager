import XCTest

/// The MCP server of `ocelot-mcp` against an in-memory transport: lines in,
/// lines out, the app replaced by a stub that records what reached it.
final class MCPServerTests: XCTestCase {
  private var calls: [AutomationRequest] = []
  private var answer: AutomationEvent.Reply = .success(.object(["ok": .bool(true)]))

  private func makeServer() -> MCPServer {
    MCPServer(appVersion: "9.9") { [unowned self] request in
      calls.append(request)
      return answer
    }
  }

  /// Sends `text` as one line and decodes the single answer line.
  private func exchange(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws
    -> JSONValue
  {
    let answer = try XCTUnwrap(makeServer().handle(Data(text.utf8)), file: file, line: line)
    XCTAssertEqual(answer.last, UInt8(ascii: "\n"), "one message per line", file: file, line: line)
    XCTAssertNil(answer.dropLast().firstIndex(of: UInt8(ascii: "\n")), file: file, line: line)
    return try JSONDecoder().decode(JSONValue.self, from: answer)
  }

  private func request(_ method: String, id: String = "1", params: String = "{}") -> String {
    #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#
  }

  // MARK: Lifecycle

  func testInitializeAnswersTheClientsVersionAndTheTools() throws {
    let reply = try exchange(
      request(
        "initialize",
        params: #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t"}}"#))
    XCTAssertEqual(reply["id"], .number(1))
    let result = try XCTUnwrap(reply["result"])
    XCTAssertEqual(result["protocolVersion"], .string("2025-06-18"))
    XCTAssertNotNil(result["capabilities"]?["tools"])
    XCTAssertEqual(result["serverInfo"]?["version"], .string("9.9"))
    XCTAssertEqual(result["serverInfo"]?["name"], .string("ocelot"))
    XCTAssertNotNil(result["instructions"]?.stringValue)
  }

  func testAnUnknownProtocolVersionGetsTheNewest() throws {
    let reply = try exchange(request("initialize", params: #"{"protocolVersion":"1999-01-01"}"#))
    XCTAssertEqual(
      reply["result"]?["protocolVersion"], .string(MCPServer.protocolVersions[0]))
  }

  func testNotificationsGetNoAnswer() {
    let server = makeServer()
    XCTAssertNil(
      server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))
    XCTAssertNil(
      server.handle(
        Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#.utf8)
      ))
  }

  func testPingAndStringIDsAreEchoed() throws {
    let reply = try exchange(request("ping", id: #""abc""#))
    XCTAssertEqual(reply["id"], .string("abc"))
    XCTAssertEqual(reply["result"], .object([:]))
  }

  // MARK: Tools

  func testToolsListDescribesEveryToolWithAClosedSchema() throws {
    let tools = try XCTUnwrap(exchange(request("tools/list"))["result"]?["tools"])
    guard case .array(let list) = tools else { return XCTFail("tools is a list") }
    XCTAssertEqual(
      Set(list.compactMap { $0["name"]?.stringValue }), Set(AutomationTool.allCases.map(\.rawValue))
    )
    for tool in list {
      XCTAssertEqual(tool["inputSchema"]?["type"], .string("object"))
      XCTAssertEqual(tool["inputSchema"]?["additionalProperties"], .bool(false))
      XCTAssertNotNil(tool["description"]?.stringValue)
    }
    let reveal = try XCTUnwrap(list.first { $0["name"] == .string("reveal") })
    XCTAssertEqual(reveal["inputSchema"]?["required"], .array([.string("paths")]))
    XCTAssertEqual(reveal["annotations"]?["readOnlyHint"], .bool(false))
    XCTAssertEqual(reveal["annotations"]?["destructiveHint"], .bool(false))
    let close = try XCTUnwrap(list.first { $0["name"] == .string("close_tab") })
    XCTAssertEqual(close["inputSchema"]?["properties"]?["tab"]?["type"], .string("integer"))
    XCTAssertEqual(close["annotations"]?["destructiveHint"], .bool(true), "it takes a tab away")
    XCTAssertEqual(close["annotations"]?["idempotentHint"], .bool(false))
  }

  func testAToolCallReachesTheAppAndItsAnswerIsText() throws {
    answer = .success(.object(["opened": .string("/tmp/x")]))
    let reply = try exchange(
      request("tools/call", params: #"{"name":"open_folder","arguments":{"path":"/tmp/x"}}"#))
    XCTAssertEqual(calls, [.openFolder(path: "/tmp/x")])
    let result = try XCTUnwrap(reply["result"])
    XCTAssertEqual(result["isError"], .bool(false))
    let text = try XCTUnwrap(result["content"]?.firstText)
    XCTAssertTrue(text.contains(#""opened" : "/tmp/x""#), text)
  }

  func testTheAppsFailureIsAToolErrorTheModelCanRead() throws {
    answer = .failure("No Ocelot window is open.")
    let reply = try exchange(request("tools/call", params: #"{"name":"get_selection"}"#))
    XCTAssertEqual(reply["result"]?["isError"], .bool(true))
    XCTAssertEqual(reply["result"]?["content"]?.firstText, "No Ocelot window is open.")
  }

  func testBadArgumentsNeverReachTheApp() throws {
    let bad = [
      #"{"name":"reveal","arguments":{"paths":[]}}"#,
      #"{"name":"reveal","arguments":{"paths":"/tmp"}}"#,
      #"{"name":"open_folder","arguments":{"path":"relative/dir"}}"#,
      #"{"name":"open_folder","arguments":{"path":"/tmp","extra":1}}"#,
      #"{"name":"get_selection","arguments":[1]}"#,
    ]
    for params in bad {
      let reply = try exchange(request("tools/call", params: params))
      XCTAssertEqual(reply["result"]?["isError"], .bool(true), params)
    }
    XCTAssertTrue(calls.isEmpty)
  }

  func testAnUnknownToolIsAProtocolError() throws {
    let reply = try exchange(request("tools/call", params: #"{"name":"delete_everything"}"#))
    XCTAssertEqual(reply["error"]?["code"], .number(-32_602))
    XCTAssertTrue(calls.isEmpty)
  }

  // MARK: Malformed

  func testMalformedMessagesGetJSONRPCErrors() throws {
    let parse = try exchange("{not json")
    XCTAssertEqual(parse["error"]?["code"], .number(-32_700))
    XCTAssertEqual(parse["id"], .null)

    let noVersion = try exchange(#"{"id":7,"method":"ping"}"#)
    XCTAssertEqual(noVersion["error"]?["code"], .number(-32_600))
    XCTAssertEqual(noVersion["id"], .number(7), "the id is kept where it can be read")

    for text in ["[]", "42", #""text""#, #"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#] {
      XCTAssertEqual(try exchange(text)["error"]?["code"], .number(-32_600), text)
    }
    XCTAssertEqual(
      try exchange(request("resources/list"))["error"]?["code"], .number(-32_601))
  }

  func testDeeplyNestedInputIsRefusedBeforeDecoding() throws {
    let depth = JSONValue.maxDepth + 10
    let text = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    XCTAssertEqual(try exchange(text)["error"]?["code"], .number(-32_700))
  }

  func testTheOversizedAnswerIsAnErrorWithoutAnID() throws {
    let reply = try JSONDecoder().decode(JSONValue.self, from: MCPServer.oversizedRequestAnswer)
    XCTAssertEqual(reply["error"]?["code"], .number(-32_600))
    XCTAssertEqual(reply["id"], .null)
  }

  // MARK: Client configuration

  func testTheConfigurationNamesTheHelperUnescaped() throws {
    let path = "/Applications/Ocelot File Manager.app/Contents/MacOS/ocelot-mcp"
    let snippet = MCPClientConfig.snippet(helperPath: path)
    XCTAssertTrue(snippet.contains(path), "slashes and spaces stay readable")
    let parsed = try JSONDecoder().decode(JSONValue.self, from: Data(snippet.utf8))
    XCTAssertEqual(parsed["mcpServers"]?["ocelot"]?["command"], .string(path))
  }
}

extension JSONValue {
  /// The text of a tool result's first content block.
  fileprivate var firstText: String? {
    guard case .array(let blocks) = self else { return nil }
    return blocks.first?["text"]?.stringValue
  }
}
