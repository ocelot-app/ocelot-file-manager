import XCTest

final class PluginRPCTests: XCTestCase {
  func testFramingSplitAndMergedChunks() throws {
    let a = try RPCFraming.frame(
      .request(id: 1, method: "execute", params: .object(["x": .number(1)])))
    let b = try RPCFraming.frame(.response(id: 1, result: .string("ok"), error: nil))
    var parser = RPCFrameParser()
    // Merged: two frames in one chunk.
    var bodies = parser.append(a + b)
    XCTAssertEqual(bodies.count, 2)
    XCTAssertEqual(
      try RPCMessage.decode(bodies[0]),
      .request(id: 1, method: "execute", params: .object(["x": .number(1)])))
    XCTAssertEqual(
      try RPCMessage.decode(bodies[1]), .response(id: 1, result: .string("ok"), error: nil))
    // Split: byte by byte.
    bodies = []
    for byte in a { bodies += parser.append(Data([byte])) }
    XCTAssertEqual(bodies.count, 1)
    XCTAssertEqual(
      try RPCMessage.decode(bodies[0]),
      .request(id: 1, method: "execute", params: .object(["x": .number(1)])))
  }

  func testHugeBodyAndGarbagePrefixResync() throws {
    let big = String(repeating: "x", count: 1_000_000)
    let frame = try RPCFraming.frame(
      .notification(method: "log", params: .object(["message": .string(big)])))
    var parser = RPCFrameParser()
    var bodies: [Data] = []
    var offset = 0
    while offset < frame.count {
      let end = min(frame.count, offset + 65_536)
      bodies += parser.append(frame[offset..<end])
      offset = end
    }
    XCTAssertEqual(bodies.count, 1)
    guard case .notification(let method, let params) = try RPCMessage.decode(bodies[0]) else {
      return XCTFail()
    }
    XCTAssertEqual(method, "log")
    XCTAssertEqual(params["message"]?.stringValue?.count, 1_000_000)

    var resync = RPCFrameParser()
    let junk = Data("Welcome banner printed by a chatty plugin\nContent-Length: nope\r\n\r\n".utf8)
    let good = try RPCFraming.frame(.response(id: 7, result: nil, error: "boom"))
    let out = resync.append(junk + good)
    XCTAssertEqual(out.count, 1)
    XCTAssertEqual(try RPCMessage.decode(out[0]), .response(id: 7, result: nil, error: "boom"))
    XCTAssertGreaterThan(resync.droppedBytes, 0)
  }

  func testTypedParamsRoundTripAndMalformed() throws {
    let context = CommandContext(selectionPaths: ["/a"], directoryPath: "/d", paneID: "p")
    let params = try JSONValue(
      encoding: RPCMethod.ExecuteParams(command: "c.run", context: context))
    let message = RPCMessage.request(id: 3, method: RPCMethod.execute, params: params)
    let decoded = try RPCMessage.decode(try message.encoded())
    guard case .request(let id, let method, let p) = decoded else { return XCTFail() }
    XCTAssertEqual(id, 3)
    XCTAssertEqual(method, "execute")
    XCTAssertEqual(try p.decode(RPCMethod.ExecuteParams.self).context, context)
    XCTAssertThrowsError(try RPCMessage.decode(Data("[1,2]".utf8)))
    XCTAssertThrowsError(try RPCMessage.decode(Data("{\"result\":1}".utf8)), "response without id")
  }

  func testHostileNumbersAndOversizedFramesAreRejected() throws {
    XCTAssertThrowsError(
      try RPCMessage.decode(Data(#"{"id": 1e300, "result": null}"#.utf8)),
      "out-of-range id is malformed, not a trap")
    XCTAssertThrowsError(try RPCMessage.decode(Data(#"{"id": 1.5, "result": null}"#.utf8)))
    XCTAssertEqual(JSONValue.number(3).intValue, 3)
    XCTAssertNil(JSONValue.number(.nan).intValue)

    var parser = RPCFrameParser()
    let huge = Data("Content-Length: 9223372036854775807\r\n\r\n".utf8)
    XCTAssertTrue(parser.append(huge).isEmpty)
    XCTAssertGreaterThan(parser.droppedBytes, 0, "an impossible length is a junk header")
    let good = try RPCFraming.frame(.response(id: 1, result: nil, error: nil))
    XCTAssertEqual(parser.append(good).count, 1, "the stream resyncs after the junk header")

    var flood = RPCFrameParser()
    let junk = Data(repeating: 0x41, count: RPCFrameParser.maxBodyLength + 1_024)
    XCTAssertTrue(flood.append(junk).isEmpty)
    XCTAssertGreaterThan(
      flood.droppedBytes, junk.count - 64, "a headerless flood is discarded, not buffered")
  }

  func testWireColumnValues() {
    XCTAssertEqual(ColumnValue(wire: .string("t")), .text("t"))
    XCTAssertEqual(ColumnValue(wire: .number(3)), .text("3"))
    XCTAssertEqual(ColumnValue(wire: .number(2.5)), .text("2.5"))
    XCTAssertEqual(
      ColumnValue(wire: .object(["symbol": .string("pencil"), "color": .string("orange")])),
      .badge(symbol: "pencil", colorName: "orange"))
    XCTAssertEqual(ColumnValue(wire: .object(["color": .string("x")])), .empty)
    XCTAssertEqual(ColumnValue(wire: .null), .empty)
  }

  /// Runs `body` on a thread with the stack a GCD queue gives a plugin, where
  /// a recursive parse of a hostile stream would overflow.
  private func onSmallStack(_ body: @escaping () -> Void) {
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
      body()
      done.signal()
    }
    thread.stackSize = 512 * 1_024
    thread.start()
    done.wait()
  }

  func testThousandsOfJunkHeadersInOneChunkDoNotOverflowTheStack() throws {
    let good = try RPCFraming.frame(.response(id: 1, result: nil, error: nil))
    let junk = Data(String(repeating: "\r\n\r\n", count: 16_384).utf8)
    var bodies: [Data] = []
    var dropped = 0
    onSmallStack {
      var parser = RPCFrameParser()
      bodies = parser.append(junk + good)
      dropped = parser.droppedBytes
    }
    XCTAssertEqual(bodies.count, 1, "the frame after the junk is delivered")
    XCTAssertEqual(dropped, junk.count)
  }

  // MARK: Hardening (G4)

  /// A frame nested past the limit is refused before the recursive decoder
  /// runs, on a stack the size a plugin queue has; brackets inside strings
  /// do not count.
  func testDeeplyNestedFramesAreRefusedBeforeDecoding() {
    let deep = Data(
      (#"{"id":1,"result":"# + String(repeating: "[", count: 100_000)).utf8)
    var thrown: Error?
    onSmallStack {
      do { _ = try RPCMessage.decode(deep) } catch { thrown = error }
    }
    XCTAssertEqual(
      thrown as? RPCError, .malformed("nested deeper than \(JSONValue.maxDepth) levels"))
    let quoted = Data(
      (#"{"id":1,"result":""# + String(repeating: "[", count: 1_000) + #"\"]"}"#).utf8)
    XCTAssertNoThrow(try RPCMessage.decode(quoted))
    XCTAssertFalse(JSONValue.nestsDeeper(than: 2, Data(#"[[1],[2]]"#.utf8)))
    XCTAssertTrue(JSONValue.nestsDeeper(than: 2, Data(#"[[[1]]]"#.utf8)))
  }

  func testColumnTextAndNamesAreCappedForBothTiers() {
    let long = String(repeating: "x", count: ColumnValue.maxWireText * 4)
    guard case .text(let text) = ColumnValue(wire: .string(long)) else { return XCTFail() }
    XCTAssertEqual(text.count, ColumnValue.maxWireText)
    let longName = String(repeating: "s", count: ColumnValue.maxWireName + 1)
    XCTAssertEqual(ColumnValue(wire: .object(["symbol": .string(longName)])), .empty)
    XCTAssertEqual(
      ColumnValue(wire: .object(["symbol": .string("star"), "color": .string(longName)])),
      .badge(symbol: "star", colorName: "gray"))
  }
}
