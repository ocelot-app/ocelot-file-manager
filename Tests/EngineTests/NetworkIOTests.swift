import XCTest

final class NetworkIOTests: XCTestCase {
  struct Boom: Error {}

  func testValueAndErrorPropagate() async throws {
    let value = try await NetworkIO.run(timeout: .seconds(2)) { 41 + 1 }
    XCTAssertEqual(value, 42)
    do {
      _ = try await NetworkIO.run(timeout: .seconds(2)) { () throws -> Int in throw Boom() }
      XCTFail("error must propagate")
    } catch is Boom {
    }
  }

  /// The hung call ends only when the test lets it: the caller got its
  /// answer while the work was still blocked, with no margin on the clock.
  func testTimeoutFiresBeforeAHungCallReturns() async {
    let serverAnswers = DispatchSemaphore(value: 0)
    defer { serverAnswers.signal() }
    do {
      _ = try await NetworkIO.run(timeout: .milliseconds(300), path: "/Volumes/dead") {
        () throws -> Int in
        serverAnswers.wait()  // a share whose server went away
        return 1
      }
      XCTFail("must time out")
    } catch {
      XCTAssertEqual(error as? FileSystemError, .timedOut(path: "/Volumes/dead"))
    }
  }

  func testLateResultIsDiscardedWithoutDoubleResume() async throws {
    // The timed-out work finishes later and tries to resume: the gate must swallow it.
    _ = try? await NetworkIO.run(timeout: .milliseconds(100)) { () throws -> Int in
      Thread.sleep(forTimeInterval: 0.4)
      return 7
    }
    try await Task.sleep(for: .milliseconds(600))  // let the late closure run its resume attempt
    let again = try await NetworkIO.run(timeout: .seconds(2)) { 3 }
    XCTAssertEqual(again, 3, "the queue keeps working after a discarded late result")
  }

  func testManyHungCallsDoNotStarveOthers() async throws {
    // Ten hung calls in flight; a fresh quick call must still complete promptly.
    for _ in 0..<10 {
      Task {
        _ = try? await NetworkIO.run(timeout: .seconds(3)) {
          Thread.sleep(forTimeInterval: 2)
          return 0
        }
      }
    }
    let t0 = Date()
    let quick = try await NetworkIO.run(timeout: .seconds(2)) { 1 }
    XCTAssertEqual(quick, 1)
    XCTAssertLessThan(Date().timeIntervalSince(t0), 1.0)
  }

  /// The work is held until the test lets it go, so no margin on the clock
  /// decides whether the caller was released first.
  func testCancellationReleasesTheCallerWhileTheWorkKeepsBlocking() async throws {
    let workMayEnd = DispatchSemaphore(value: 0)
    defer { workMayEnd.signal() }
    let task = Task {
      try await NetworkIO.run(timeout: .seconds(30)) { () -> Int in
        workMayEnd.wait()
        return 1
      }
    }
    try await Task.sleep(for: .milliseconds(50))  // lets the work start; either order must hold
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("a cancelled call must not deliver a result")
    } catch is CancellationError {
    } catch {
      XCTFail("expected CancellationError, got \(error)")
    }
  }
}
