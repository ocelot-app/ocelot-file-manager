import XCTest

/// A plugin's toasts and log lines are bounded in length and rate: each one
/// is work on the main actor, and a looping script cannot be stopped.
final class PluginOutputLimiterTests: XCTestCase {
  func testRatesRefillWithTheClockAndDropsAreReportedOnce() {
    var now: TimeInterval = 0
    let limiter = PluginOutputLimiter(clock: { now })
    for _ in 0..<PluginOutputLimiter.notificationsPerMinute {
      XCTAssertTrue(limiter.admitNotification())
    }
    XCTAssertFalse(limiter.admitNotification(), "the minute's budget is spent")
    now += 6
    XCTAssertTrue(limiter.admitNotification(), "one toast per six seconds comes back")
    XCTAssertFalse(limiter.admitNotification())

    for _ in 0..<PluginOutputLimiter.logLinesPerSecond {
      XCTAssertEqual(limiter.admitLog(), .allowed)
    }
    for _ in 0..<5 { XCTAssertEqual(limiter.admitLog(), .dropped) }
    now += 1  // a full second's budget is back
    XCTAssertEqual(
      limiter.admitLog(), .allowedAfterDropping(5), "the next admitted line carries the count")
    XCTAssertEqual(limiter.admitLog(), .allowed, "and only that one")
    for _ in 0..<(PluginOutputLimiter.logLinesPerSecond - 2) {
      XCTAssertEqual(limiter.admitLog(), .allowed)
    }
    XCTAssertEqual(limiter.admitLog(), .dropped)
    now += 10
    XCTAssertEqual(limiter.admitLog(), .allowedAfterDropping(1))
    XCTAssertEqual(limiter.admitLog(), .allowed)
  }

  func testLimitedServicesCutAndThrottle() {
    var now: TimeInterval = 0
    let limiter = PluginOutputLimiter(clock: { now })
    let recorder = Recorder()
    let services = recorder.services.limited(by: limiter)
    services.notify(
      PluginNotice(
        plugin: "P", title: "t", body: String(repeating: "x", count: 10_000), level: .warning))
    XCTAssertEqual(
      recorder.notices.first?.count, "t: ".count + PluginOutputLimiter.maxNotificationLength + 1,
      "cut, with an ellipsis")
    XCTAssertTrue(recorder.notices.first?.hasSuffix("…") == true)
    XCTAssertEqual(recorder.noticeLevels, [.warning], "the level passes the limiter untouched")
    XCTAssertEqual(recorder.noticePlugins, ["P"], "and so does the plugin's name")
    for _ in 0..<200 { services.log("p", "info", "line") }
    XCTAssertEqual(
      recorder.logs.count, PluginOutputLimiter.logLinesPerSecond, "the rest is dropped on the spot")
    now += 1
    services.log("p", "info", "after")
    XCTAssertTrue(
      recorder.logs[recorder.logs.count - 2].contains("100 log lines dropped"),
      "\(recorder.logs.suffix(2))")
    XCTAssertTrue(recorder.logs.last?.hasSuffix("after") == true)
    for _ in 0..<20 {
      services.notify(PluginNotice(plugin: "P", title: "t", body: "b", level: .info))
    }
    XCTAssertEqual(recorder.notices.count, PluginOutputLimiter.notificationsPerMinute)
  }

  func testAPluginsLogLevelIsOneOfAFixedSet() {
    XCTAssertEqual(PluginOutputLimiter.level("ERROR"), "error")
    XCTAssertEqual(PluginOutputLimiter.level("stderr"), "stderr")
    XCTAssertEqual(PluginOutputLimiter.level("<b>critical</b>"), "info")
  }
}
