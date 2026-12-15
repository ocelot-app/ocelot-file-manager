import XCTest

/// Reading the client's pipe: a message is handed on while the pipe stays
/// open, as an MCP client keeps it open waiting for the answer.
final class MCPInputTests: XCTestCase {
  /// Far longer than a read of bytes already in the pipe takes.
  private let deadline: DispatchTimeInterval = .seconds(5)

  func testAMessageArrivesWhileThePipeStaysOpen() throws {
    let pipe = Pipe()
    defer { try? pipe.fileHandleForWriting.close() }
    let line = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8 + [UInt8(ascii: "\n")])
    try pipe.fileHandleForWriting.write(contentsOf: line)
    let read = readInBackground(pipe.fileHandleForReading.fileDescriptor)
    guard read.done.wait(timeout: .now() + deadline) == .success else {
      try pipe.fileHandleForWriting.close()  // lets the stuck read end
      return XCTFail("the read waited for more bytes or the end of the pipe")
    }
    XCTAssertEqual(read.result(), line)
  }

  func testTheEndOfThePipeEndsTheInput() throws {
    let pipe = Pipe()
    try pipe.fileHandleForWriting.write(contentsOf: Data("x".utf8))
    try pipe.fileHandleForWriting.close()
    let descriptor = pipe.fileHandleForReading.fileDescriptor
    XCTAssertEqual(MCPInput.nextChunk(from: descriptor), Data("x".utf8))
    XCTAssertNil(MCPInput.nextChunk(from: descriptor))
  }

  func testABadDescriptorEndsTheInput() {
    XCTAssertNil(MCPInput.nextChunk(from: -1))
  }

  /// The read on its own thread, so a read that blocks fails the test instead of hanging it.
  private func readInBackground(_ descriptor: Int32) -> (
    done: DispatchSemaphore, result: () -> Data?
  ) {
    let done = DispatchSemaphore(value: 0)
    let box = ResultBox()
    Thread.detachNewThread {
      box.set(MCPInput.nextChunk(from: descriptor))
      done.signal()
    }
    return (done, box.get)
  }
}

/// The background read's result. The lock guards `value`: the reading
/// thread writes it, the test reads it after the semaphore.
private final class ResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Data?

  func set(_ data: Data?) {
    lock.lock()
    value = data
    lock.unlock()
  }

  func get() -> Data? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
