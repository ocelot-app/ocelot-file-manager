import XCTest

/// A window's notices: one queue per level, warnings above information,
/// oldest first, and a count only when there is more than one.
final class WindowNoticesTests: XCTestCase {
  private func renamed(_ name: String) -> RenamedItem {
    RenamedItem(original: name, local: "\(name) 2", keptBy: name.uppercased())
  }

  func testOneNoticeIsOneStackWithoutACount() {
    var notices = WindowNotices()
    XCTAssertTrue(notices.isEmpty)
    XCTAssertEqual(notices.stacks, [])
    notices.post("saved", level: .info)
    XCTAssertEqual(notices.stacks.map(\.level), [.info])
    XCTAssertEqual(notices.stacks.first?.count, 1, "the view shows a count only above one")
    XCTAssertEqual(notices.shownText(.info), "saved")
    XCTAssertNil(notices.shownText(.warning))
  }

  func testNoticesOfOneLevelWaitBehindTheOldestAndDismissBringsUpTheNext() {
    var notices = WindowNotices()
    for text in ["first", "second", "third"] { notices.post(text, level: .info) }
    XCTAssertEqual(notices.stacks.count, 1, "one banner for the level, whatever the number")
    XCTAssertEqual(notices.shownText(.info), "first")
    XCTAssertEqual(notices.stacks.first?.count, 3)
    notices.dismiss(.info)
    XCTAssertEqual(notices.shownText(.info), "second")
    XCTAssertEqual(notices.stacks.first?.count, 2)
    notices.dismiss(.info)
    XCTAssertEqual(notices.shownText(.info), "third")
    XCTAssertEqual(notices.stacks.first?.count, 1)
    notices.dismiss(.info)
    XCTAssertTrue(notices.isEmpty)
    notices.dismiss(.info)
    XCTAssertTrue(notices.isEmpty, "dismissing nothing is nothing")
  }

  func testThereIsOneStackPerLevelWithWarningsFirstWhateverCameFirst() {
    var notices = WindowNotices()
    notices.post("info 1", level: .info)
    notices.post("warning 1", level: .warning)
    notices.post("info 2", level: .info)
    XCTAssertEqual(notices.stacks.map(\.level), [.warning, .info])
    XCTAssertEqual(notices.stacks.map(\.count), [1, 2])
    XCTAssertEqual(notices.stacks.map(\.shown.text), ["warning 1", "info 1"])
    notices.dismiss(.warning)
    XCTAssertEqual(notices.stacks.map(\.level), [.info], "the other level stays as it was")
    XCTAssertEqual(notices.shownText(.info), "info 1")
    notices.post("warning 2", level: .warning)
    XCTAssertEqual(notices.stacks.map(\.shown.text), ["warning 2", "info 1"])
  }

  func testLaterRenamedDownloadsJoinTheNoticeThatIsShownOrWaiting() throws {
    var shown = WindowNotices()
    shown.postRenamedDownloads([renamed("a")])
    let one = try XCTUnwrap(shown.shownText(.info))
    XCTAssertTrue(one.contains("“a”") && one.contains("“a 2”") && one.contains("“A”"), one)
    shown.postRenamedDownloads([renamed("b"), renamed("c")])
    XCTAssertEqual(shown.stacks.first?.count, 1, "one notice, not two")
    let three = try XCTUnwrap(shown.shownText(.info))
    XCTAssertTrue(three.contains("(3)") && three.contains("“a 2”"), three)
    XCTAssertEqual(shown.stacks.map(\.level), [.info], "nothing went wrong: information")

    var waiting = WindowNotices()
    waiting.post("opened", level: .info)
    waiting.postRenamedDownloads([renamed("a")])
    waiting.post("imported", level: .info)
    waiting.postRenamedDownloads([renamed("b")])
    XCTAssertEqual(waiting.stacks.first?.count, 3, "the second download joined the waiting notice")
    waiting.dismiss(.info)
    XCTAssertTrue(waiting.shownText(.info)?.contains("(2)") == true)
    waiting.dismiss(.info)
    XCTAssertEqual(waiting.shownText(.info), "imported")

    // Once dismissed, the next download starts a count of its own.
    shown.dismiss(.info)
    shown.postRenamedDownloads([renamed("d")])
    XCTAssertFalse(shown.shownText(.info)?.contains("(") ?? true, shown.shownText(.info) ?? "")
    shown.postRenamedDownloads([])
    XCTAssertEqual(shown.stacks.first?.count, 1, "nothing renamed, nothing said")
  }

  func testATextThatAlreadyWaitsAtItsLevelIsNotAddedAgain() {
    var notices = WindowNotices()
    notices.post("same", level: .warning)
    notices.post("other", level: .warning)
    notices.post("same", level: .warning)
    notices.post("other", level: .warning)
    XCTAssertEqual(notices.stacks.map(\.count), [2])
    notices.post("same", level: .info)
    XCTAssertEqual(
      notices.stacks.map(\.count), [2, 1], "the same words at another level are another notice")
    notices.dismiss(.warning)
    notices.post("same", level: .warning)
    XCTAssertEqual(
      notices.stacks.map(\.shown.text), ["other", "same"], "said again once it was dismissed")
    XCTAssertEqual(notices.stacks.first?.count, 2)
  }

  /// A level has no cap: a busy plugin's notices are all kept.
  func testALevelHoldsAnyNumberOfNotices() {
    var notices = WindowNotices()
    notices.post("kept", level: .warning)
    let many = 250
    for index in 0..<many { notices.post("\(index)", level: .info) }
    XCTAssertEqual(notices.stacks.map(\.count), [1, many], "every one waits its turn")
    XCTAssertEqual(notices.shownText(.info), "0", "the oldest shows first")
    XCTAssertEqual(notices.shownText(.warning), "kept")
  }

  func testAPluginsLevelIsWarningOnlyWhenItSaysSo() {
    XCTAssertEqual(NoticeLevel(pluginText: "warning"), .warning)
    XCTAssertEqual(NoticeLevel(pluginText: "Warning"), .warning)
    for other in ["info", "", "error", "warn", "warning ", "⚠️"] {
      XCTAssertEqual(NoticeLevel(pluginText: other), .info, other)
    }
    XCTAssertEqual(NoticeLevel(pluginText: nil), .info)
    XCTAssertGreaterThan(NoticeLevel.warning, NoticeLevel.info)
  }

  /// A plugin writes its title and text, never the label: whatever the
  /// title claims, the notice opens with the app's words naming the plugin.
  func testAPluginsNoticeOpensWithTheAppsLabelNamingThePlugin() {
    var notices = WindowNotices()
    let notice = PluginNotice(
      plugin: "Weather", title: "Ocelot File Manager", body: "Your licence has expired",
      level: .warning)
    notices.post(notice)
    notices.post(notice)
    XCTAssertEqual(notices.stacks.first?.count, 1, "the same notice twice is one")
    XCTAssertEqual(
      notices.shownText(.warning),
      "Plugin “Weather” \u{2068}Ocelot File Manager: Your licence has expired\u{2069}")
  }

  /// Direction overrides in the name or the text stay inside their isolates.
  func testAPluginsNameAndTextCannotReorderTheLabel() {
    let label = WindowNotice.pluginLabel("x\u{202E}ppa.exe")
    XCTAssertTrue(label.hasPrefix("Plugin “\u{2068}"), label)
    XCTAssertTrue(label.hasSuffix("\u{2069}”"), label)
    let text = WindowNotice.pluginText(
      PluginNotice(plugin: "P", title: "\u{202E}t", body: "b", level: .info))
    XCTAssertEqual(text, "\u{2068}\u{202E}t: b\u{2069}")
  }
}
