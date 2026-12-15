import XCTest

/// The stdio framing: lines cut from chunks of any size, oversized lines
/// dropped without growing the buffer, the stream usable after them.
final class MCPLineReaderTests: XCTestCase {
  private func messages(_ lines: [MCPLineReader.Line]) -> [String] {
    lines.compactMap {
      if case .message(let data) = $0 { return String(data: data, encoding: .utf8) }
      return nil
    }
  }

  func testLinesAreCutAcrossChunks() {
    var reader = MCPLineReader(maxLineBytes: 100)
    XCTAssertEqual(reader.append(Data(#"{"a":"#.utf8)), [])
    XCTAssertEqual(
      messages(reader.append(Data("1}\n{\"b\":2}\n{\"c\"".utf8))), [#"{"a":1}"#, #"{"b":2}"#])
    XCTAssertEqual(
      messages(reader.append(Data(":3}\r\n".utf8))), [#"{"c":3}"#], "CRLF ends a line too")
  }

  func testBlankLinesAreSkipped() {
    var reader = MCPLineReader(maxLineBytes: 100)
    XCTAssertEqual(reader.append(Data("\n  \n\r\n".utf8)), [])
  }

  func testAnOversizedLineInOneChunkIsReportedOnce() {
    var reader = MCPLineReader(maxLineBytes: 10)
    let lines = reader.append(Data((String(repeating: "x", count: 50) + "\n{}\n").utf8))
    XCTAssertEqual(lines, [.oversized, .message(Data("{}".utf8))])
  }

  func testAnEndlessLineIsDroppedAsItGrowsAndTheStreamRecovers() {
    var reader = MCPLineReader(maxLineBytes: 10)
    XCTAssertEqual(reader.append(Data(String(repeating: "x", count: 8).utf8)), [])
    XCTAssertEqual(reader.append(Data(String(repeating: "x", count: 8).utf8)), [.oversized])
    XCTAssertEqual(
      reader.append(Data(String(repeating: "x", count: 1_000).utf8)), [],
      "reported once, kept never")
    XCTAssertEqual(messages(reader.append(Data("tail\n{\"ok\":1}\n".utf8))), [#"{"ok":1}"#])
  }

  func testALineExactlyAtTheLimitPasses() {
    var reader = MCPLineReader(maxLineBytes: 10)
    let exact = String(repeating: "y", count: 10)
    XCTAssertEqual(messages(reader.append(Data((exact + "\n").utf8))), [exact])
    let over = String(repeating: "y", count: 11)
    XCTAssertEqual(reader.append(Data((over + "\n").utf8)), [.oversized])
  }
}
