import XCTest

final class NavigationHistoryTests: XCTestCase {
  let a = URL(fileURLWithPath: "/a", isDirectory: true)
  let b = URL(fileURLWithPath: "/b", isDirectory: true)
  let c = URL(fileURLWithPath: "/c", isDirectory: true)

  func testVisitBackForward() {
    var h = NavigationHistory()
    XCTAssertFalse(h.canGoBack)
    h.visit(a)
    h.visit(b)
    h.visit(c)
    XCTAssertEqual(h.current, c)
    XCTAssertEqual(h.goBack(), b)
    XCTAssertEqual(h.goBack(), a)
    XCTAssertNil(h.goBack())
    XCTAssertTrue(h.canGoForward)
    XCTAssertEqual(h.goForward(), b)
    XCTAssertEqual(h.current, b)
  }

  func testVisitClearsForwardAndIgnoresSameURL() {
    var h = NavigationHistory()
    h.visit(a)
    h.visit(b)
    h.goBack()
    XCTAssertTrue(h.canGoForward)
    h.visit(c)
    XCTAssertFalse(h.canGoForward)
    XCTAssertEqual(h.backStack, [a])
    h.visit(c)
    XCTAssertEqual(h.backStack, [a], "re-visiting the current URL must not push history")
  }

  func testReplacingTheCurrentEntryKeepsBackAndForward() {
    var history = NavigationHistory(current: URL(fileURLWithPath: "/a", isDirectory: true))
    history.visit(URL(fileURLWithPath: "/a/b", isDirectory: true))
    history.replaceCurrent(with: URL(fileURLWithPath: "/a/c", isDirectory: true))
    XCTAssertEqual(history.current?.path, "/a/c")
    XCTAssertEqual(history.goBack()?.path, "/a")
    XCTAssertEqual(history.goForward()?.path, "/a/c")
  }
}
