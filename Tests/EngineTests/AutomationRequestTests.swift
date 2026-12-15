import XCTest

/// Tool calls as a client sends them, and the private Apple Event that
/// carries them to the app: what is accepted, what is refused, and that both
/// ends read the same bytes.
final class AutomationRequestTests: XCTestCase {
  private func parse(_ tool: String, _ arguments: JSONValue?) throws -> AutomationRequest {
    try AutomationRequest.parse(tool: tool, arguments: arguments)
  }

  func testEveryToolParsesWithItsArguments() throws {
    XCTAssertEqual(try parse("get_selection", nil), .getSelection)
    XCTAssertEqual(try parse("get_front_window", .object([:])), .getFrontWindow)
    XCTAssertEqual(try parse("list_windows", .null), .listWindows)
    XCTAssertEqual(
      try parse("open_folder", .object(["path": .string("~/Projects")])),
      .openFolder(path: "~/Projects"))
    XCTAssertEqual(
      try parse("reveal", .object(["paths": .array([.string("/a"), .string("/b")])])),
      .reveal(paths: ["/a", "/b"]))
    XCTAssertEqual(
      try parse("select", .object(["paths": .array([.string("/a")])])), .select(paths: ["/a"]))
    XCTAssertEqual(
      try parse("navigate", .object(["path": .string("/Volumes/Data")])),
      .navigate(path: "/Volumes/Data"))
    XCTAssertEqual(try parse("activate_tab", .object(["tab": .number(2)])), .activateTab(number: 2))
    XCTAssertEqual(try parse("close_tab", .object(["tab": .number(1)])), .closeTab(number: 1))
  }

  func testEveryRequestSurvivesItsOwnArguments() throws {
    let requests: [AutomationRequest] = [
      .getSelection, .getFrontWindow, .listWindows, .openFolder(path: "/x"),
      .reveal(paths: ["/a"]), .select(paths: ["/a", "/b"]), .navigate(path: "~/x"),
      .activateTab(number: 3), .closeTab(number: AutomationLimits.maxTabNumber),
    ]
    for request in requests {
      XCTAssertEqual(try parse(request.tool.rawValue, request.arguments), request)
    }
  }

  func testHostileArgumentsAreRefused() {
    let longPath = "/" + String(repeating: "a", count: AutomationLimits.maxPathBytes)
    let tooMany = JSONValue.array(
      Array(repeating: .string("/a"), count: AutomationLimits.maxPaths + 1))
    let cases: [(String, JSONValue?)] = [
      ("rm_rf", nil),
      ("get_selection", .object(["path": .string("/x")])),
      ("get_selection", .array([])),
      ("open_folder", nil),
      ("open_folder", .object(["path": .number(1)])),
      ("open_folder", .object(["path": .string("relative")])),
      ("open_folder", .object(["path": .string("~other/dir")])),
      ("open_folder", .object(["path": .string("/a\u{0}b")])),
      ("open_folder", .object(["path": .string(longPath)])),
      ("reveal", .object(["paths": .array([])])),
      ("reveal", .object(["paths": tooMany])),
      ("reveal", .object(["paths": .array([.string("/a"), .bool(true)])])),
      ("select", .object(["paths": .string("/a")])),
      ("navigate", .object(["path": .string("Documents")])),
      ("navigate", .object(["paths": .array([.string("/a")])])),
      ("activate_tab", nil),
      ("activate_tab", .object(["tab": .number(0)])),
      ("activate_tab", .object(["tab": .number(-1)])),
      ("activate_tab", .object(["tab": .number(2.5)])),
      ("activate_tab", .object(["tab": .number(1e300)])),
      ("activate_tab", .object(["tab": .string("2")])),
      ("close_tab", .object(["tab": .number(Double(AutomationLimits.maxTabNumber + 1))])),
      ("close_tab", .object(["tab": .number(1), "window": .number(1)])),
    ]
    for (tool, arguments) in cases {
      XCTAssertThrowsError(try parse(tool, arguments), "\(tool) \(String(describing: arguments))")
    }
  }

  func testAPathAtTheLimitIsAccepted() throws {
    let path = "/" + String(repeating: "a", count: AutomationLimits.maxPathBytes - 1)
    XCTAssertEqual(
      try parse("open_folder", .object(["path": .string(path)])), .openFolder(path: path))
  }

  func testAnUnknownToolNameIsCutInItsMessage() {
    let name = String(repeating: "n", count: 10_000)
    XCTAssertThrowsError(try parse(name, nil)) { error in
      guard case AutomationInputError.unknownTool(let echoed) = error else {
        return XCTFail("\(error)")
      }
      XCTAssertLessThan(echoed.count, 100)
    }
  }

  // MARK: The Apple Event

  private let target = NSAppleEventDescriptor.currentProcess()

  func testTheEventCarriesTheRequestBothWays() throws {
    let request = AutomationRequest.reveal(paths: ["/tmp/a b", "/tmp/ü"])
    let event = try AutomationEvent.requestDescriptor(request, target: target)
    XCTAssertEqual(event.eventClass, FourCharCode(code: "OcMp"))
    XCTAssertEqual(event.eventID, FourCharCode(code: "tool"))
    XCTAssertEqual(try AutomationEvent.request(from: event), request)
  }

  func testRepliesRoundTrip() throws {
    for outcome: AutomationEvent.Reply in [
      .success(.object(["count": .number(2), "items": .array([])])), .failure("No window."),
    ] {
      let reply = NSAppleEventDescriptor.record()
      AutomationEvent.fill(reply, with: outcome)
      XCTAssertEqual(try AutomationEvent.reply(from: reply), outcome)
    }
  }

  func testTheAppRefusesEventsItDidNotExpect() throws {
    let cases = [
      #"{"v":2,"tool":"get_selection"}"#, #"{"tool":"get_selection"}"#, #"{"v":1}"#,
      #"{"v":1,"tool":"select","arguments":{"paths":"/x"}}"#, "[1,2]", "not json",
      String(repeating: "[", count: 100) + String(repeating: "]", count: 100),
    ]
    for payload in cases {
      let event = event(carrying: NSAppleEventDescriptor(string: payload))
      XCTAssertThrowsError(try AutomationEvent.request(from: event), payload)
    }
    XCTAssertThrowsError(
      try AutomationEvent.request(from: event(carrying: NSAppleEventDescriptor(int32: 5))))
    let huge = String(repeating: "x", count: AutomationLimits.maxRequestBytes + 1)
    XCTAssertThrowsError(
      try AutomationEvent.request(
        from: event(carrying: NSAppleEventDescriptor(string: #"{"v":1,"tool":"\#(huge)"}"#))))
  }

  func testAReplyWithoutAnswerIsAFailure() throws {
    let empty = NSAppleEventDescriptor.record()
    XCTAssertThrowsError(try AutomationEvent.reply(from: empty))
    let refusal = NSAppleEventDescriptor.record()
    refusal.setParam(NSAppleEventDescriptor(string: #"{"ok":false}"#), forKeyword: keyDirectObject)
    guard case .failure = try AutomationEvent.reply(from: refusal) else {
      return XCTFail("no result is not a success")
    }
  }

  private func event(carrying payload: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
    let event = NSAppleEventDescriptor(
      eventClass: AutomationEvent.eventClass, eventID: AutomationEvent.eventID,
      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(payload, forKeyword: keyDirectObject)
    return event
  }
}
