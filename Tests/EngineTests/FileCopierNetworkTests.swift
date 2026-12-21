import XCTest

/// Cancel during a copy from or to a network volume: the wait ends at once,
/// even while the copy itself is stuck in a read the server never answers.
final class FileCopierNetworkTests: XCTestCase {
  var sandbox: Sandbox!
  let copier = FileCopier(clones: false, reportInterval: .zero)

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Generous: the wait looks at Cancel every 100 ms, and parallel test
  /// processes slow everything down.
  private let cancelBudget = Duration.seconds(2)

  func testCancelEndsTheWaitWhileTheCopyStillHangs() async throws {
    let serverAnswers = DispatchSemaphore(value: 0)
    let copySawStop = OneShotGate()
    let copier = self.copier
    let task = Task {
      try copier.runAbandoningOnCancel { worker in
        serverAnswers.wait()
        if worker.stop?.isClaimed == true { _ = copySawStop.claim() }
      }
    }
    try await Task.sleep(for: .milliseconds(200))
    let pressed = ContinuousClock.now
    task.cancel()
    do {
      try await task.value
      XCTFail("the wait outlived Cancel")
    } catch is CancellationError {
      XCTAssertLessThan(ContinuousClock.now - pressed, cancelBudget)
    }
    serverAnswers.signal()
    let deadline = ContinuousClock.now + .seconds(10)
    while !copySawStop.isClaimed, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(copySawStop.isClaimed, "the abandoned copy is told to quit")
  }

  func testACopyThatEndsIsReportedAsItEnded() throws {
    try copier.runAbandoningOnCancel { _ in }
    XCTAssertThrowsError(
      try copier.runAbandoningOnCancel { _ in throw CocoaError(.fileWriteOutOfSpace) }
    ) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
    }
  }

  /// What the abandoned copy does once its read returns: quit, and leave nothing.
  func testAStoppedCopyQuitsAndLeavesNoPartialFile() throws {
    let source = try sandbox.file("big.bin", bytes: 8 * 1_024 * 1_024)
    let target = sandbox.root.appendingPathComponent("copy.bin")
    let stop = OneShotGate()
    _ = stop.claim()
    let stopped = FileCopier(clones: false, reportInterval: .zero, stop: stop)
    XCTAssertThrowsError(try stopped.copy(source, to: target, size: 8 * 1_024 * 1_024) { _ in }) {
      XCTAssertTrue($0 is CancellationError, "\($0)")
    }
    XCTAssertFalse(FSIdentity.exists(target))
    let left = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
    XCTAssertEqual(left.filter(StagingLedger.isStagingName), [])
  }

  func testAStoppedPackageCopyQuitsAndLeavesNothing() throws {
    let package = try sandbox.dir("Tool.app")
    _ = try sandbox.file("payload.bin", bytes: 1_024 * 1_024, in: package)
    let target = try sandbox.dir("Elsewhere").appendingPathComponent("Tool.app")
    let stop = OneShotGate()
    _ = stop.claim()
    let stopped = FileCopier(clones: false, reportInterval: .zero, stop: stop)
    XCTAssertThrowsError(try stopped.copyPackage(package, to: target) { _, _ in }) {
      XCTAssertTrue($0 is CancellationError, "\($0)")
    }
    let left = try FileManager.default.contentsOfDirectory(
      atPath: target.deletingLastPathComponent().path)
    XCTAssertEqual(left, [], "neither the package nor its staging")
  }
}
