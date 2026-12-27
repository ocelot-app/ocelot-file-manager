import XCTest

/// Running system tools for archives: streaming, limits, deadlines. Only
/// /bin and /usr/bin tools, on files in the sandbox.
final class ToolRunnerTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testStdoutArrivesCompleteAndInOrder() throws {
    let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 997) })
    let file = sandbox.root.appendingPathComponent("payload.bin")
    try bytes.write(to: file)
    var received = Data()
    let result = try ToolRunner.run("/bin/cat", arguments: [file.path], timeout: 20) { chunk in
      received.append(chunk)
      return true
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertFalse(result.timedOut)
    XCTAssertEqual(received, bytes, "every byte, in order, through several chunks")
  }

  /// More than the queue holds, taken slowly at first: the tool waits, and
  /// nothing is lost.
  func testASinkSlowerThanTheToolGetsEverything() throws {
    let size = 24 << 20
    var received = 0
    let result = try ToolRunner.run("/usr/bin/head", arguments: ["-c", "\(size)", "/dev/zero"]) {
      if received == 0 { Thread.sleep(forTimeInterval: 0.3) }
      received += $0.count
      return true
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(received, size)
  }

  func testASinkThatSaysStopEndsTheChildEarly() throws {
    var received = 0
    let started = Date()
    let result = try ToolRunner.run("/usr/bin/yes", arguments: [], timeout: 20) { chunk in
      received += chunk.count
      return received < 1_000_000
    }
    XCTAssertGreaterThanOrEqual(received, 1_000_000)
    XCTAssertFalse(result.timedOut)
    XCTAssertLessThan(Date().timeIntervalSince(started), 10, "stopped, not run to the deadline")
  }

  /// A tool that writes files says nothing on stdout: the watch is asked
  /// on time all the same, and its stop ends the child long before the deadline.
  func testAWatchThatSaysStopEndsASilentChild() throws {
    var asked = 0
    let started = Date()
    let result = try ToolRunner.run(
      "/bin/sleep", arguments: ["30"], timeout: 20,
      shouldStop: {
        asked += 1
        return asked >= 2
      })
    XCTAssertEqual(asked, 2)
    XCTAssertFalse(result.timedOut)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertLessThan(Date().timeIntervalSince(started), 10, "stopped, not run to the deadline")
  }

  func testAToolPastItsDeadlineIsStopped() throws {
    let started = Date()
    let result = try ToolRunner.run("/bin/sleep", arguments: ["10"], timeout: 0.3) { _ in true }
    XCTAssertTrue(result.timedOut)
    XCTAssertLessThan(Date().timeIntervalSince(started), 6)
  }

  func testOutputThatNeverEndsDoesNotOutrunTheDeadline() throws {
    let started = Date()
    // A sink slower than the tool: something is always waiting to be read.
    let result = try ToolRunner.run("/usr/bin/yes", arguments: [], timeout: 0.5) { _ in
      Thread.sleep(forTimeInterval: 0.01)
      return true
    }
    XCTAssertTrue(result.timedOut)
    XCTAssertLessThan(Date().timeIntervalSince(started), 6)
  }

  func testStderrAndTheExitStatusAreReported() throws {
    let result = try ToolRunner.run(
      "/bin/ls", arguments: [sandbox.root.appendingPathComponent("missing").path], timeout: 10
    ) { _ in true }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertFalse(result.stderr.isEmpty)
  }

  /// A tool asking for input it can never get (stdin is /dev/null) asks
  /// again and again; the first prompt ends it, long before the deadline.
  func testAPromptOnStderrStopsTheToolAndStderrStaysCapped() throws {
    let started = Date()
    let looping = try ToolRunner.run(
      "/bin/sh", arguments: ["-c", "while :; do printf 'Enter passphrase:' >&2; done"],
      timeout: 20, stopWhenStderrContains: "Enter passphrase")
    XCTAssertLessThan(
      Date().timeIntervalSince(started), 5, "stopped at the prompt, not at the deadline")
    XCTAssertFalse(looping.timedOut)
    XCTAssertTrue(looping.stderr.contains("Enter passphrase"))
    XCTAssertLessThanOrEqual(looping.stderr.utf8.count, ToolRunner.stderrCap)

    // `exec`: the shell becomes the waiting process, so stopping it closes the pipes
    // (a child `sleep` would keep them open after the shell is gone).
    let split = try ToolRunner.run(
      "/bin/sh",
      arguments: ["-c", "printf 'Enter pass' >&2; sleep 0.2; printf 'phrase:' >&2; exec sleep 20"],
      timeout: 30, stopWhenStderrContains: "Enter passphrase")
    XCTAssertLessThan(
      Date().timeIntervalSince(started), 10, "a prompt written in two pieces is found too")
    XCTAssertFalse(split.timedOut)

    let chatty = try ToolRunner.run(
      "/bin/sh", arguments: ["-c", "head -c 200000 /dev/zero | tr '\\0' x >&2"], timeout: 20)
    XCTAssertEqual(
      chatty.stderr.utf8.count, ToolRunner.stderrCap, "without a marker the cap still holds")
  }
}
