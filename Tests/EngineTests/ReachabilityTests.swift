import XCTest

/// The probes are held until the test lets them go: the answer arrived while
/// they were still blocked, with no margin on the clock.
final class ReachabilityTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testReachabilityRace() async throws {
    let reachable = await Reachability.check(sandbox.root, timeout: 2)
    XCTAssertTrue(reachable)
    let missing = await Reachability.check(
      sandbox.root.appendingPathComponent("missing"), timeout: 2)
    XCTAssertFalse(missing)

    let shareAnswers = DispatchSemaphore(value: 0)
    defer { shareAnswers.signal() }
    let slow = await Reachability.check(sandbox.root, timeout: 0.3) { _ in
      shareAnswers.wait()  // a hung network share
      return true
    }
    XCTAssertFalse(slow, "a probe that outlives the timeout counts as unreachable")
  }

  /// Launch probes every saved path at once. Hung shares must not pin the
  /// cooperative pool: with one per core, the deadlines could never fire.
  func testManyHungProbesAllGiveUpOnTime() async throws {
    let count = ProcessInfo.processInfo.activeProcessorCount * 2 + 2
    let root = sandbox.root
    let sharesAnswer = DispatchSemaphore(value: 0)
    defer { for _ in 0..<count { sharesAnswer.signal() } }
    let results = await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<count {
        group.addTask {
          await Reachability.check(root, timeout: 0.3) { _ in
            sharesAnswer.wait()  // a hung network share
            return true
          }
        }
      }
      var all: [Bool] = []
      for await result in group { all.append(result) }
      return all
    }
    XCTAssertEqual(results.count, count)
    XCTAssertFalse(results.contains(true), "every deadline fired while its probe still hung")
  }
}
