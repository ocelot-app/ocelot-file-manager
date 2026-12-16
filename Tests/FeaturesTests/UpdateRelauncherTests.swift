import XCTest

/// The last step of an update: the new version is in place and the app quits
/// so a shell can reopen it. Nothing here starts a real process.
@MainActor
final class UpdateRelauncherTests: XCTestCase {
  private struct ShellRefused: Error {}

  private let app = URL(fileURLWithPath: "/Applications/Ocelot File Manager.app")
  private let leftovers = URL(fileURLWithPath: "/tmp/ocelot-staging")

  func testAShellThatStartsQuitsWithoutAWord() {
    var started: [String] = []
    var told = 0
    var quit = 0
    UpdateRelauncher.relaunch(
      app: app, leftovers: leftovers,
      start: { started = $0.arguments ?? [] }, tellUser: { told += 1 }, quit: { quit += 1 })
    XCTAssertEqual(Array(started.suffix(2)), [app.path, leftovers.path], "paths go as arguments")
    XCTAssertEqual(told, 0)
    XCTAssertEqual(quit, 1)
  }

  func testAShellThatCannotStartTellsTheUserBeforeQuitting() {
    var events: [String] = []
    UpdateRelauncher.relaunch(
      app: app, leftovers: leftovers,
      start: { _ in throw ShellRefused() },
      tellUser: { events.append("told") }, quit: { events.append("quit") })
    XCTAssertEqual(events, ["told", "quit"], "the user learns to reopen it before it closes")
  }
}
