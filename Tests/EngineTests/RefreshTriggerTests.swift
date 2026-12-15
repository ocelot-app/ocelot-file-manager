import XCTest

/// `refreshWhenChanged` entries are relative paths looked up from the shown
/// folder upwards, the way git finds `.git`.
final class RefreshTriggerTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testOnlyRelativePathsWithoutParentStepsAreValid() {
    for good in [".git/index", "package.json", "a/b/c"] {
      XCTAssertTrue(RefreshTrigger.isValid(good), good)
    }
    for bad in [
      "", "/etc/passwd", "~/x", "../secret", "a/../b", "a//b", "./a", "a/.", "tab\there",
      String(repeating: "x", count: RefreshTrigger.maxLength + 1),
    ] {
      XCTAssertFalse(RefreshTrigger.isValid(bad), bad)
    }
  }

  func testTheNearestAncestorWins() throws {
    let repo = try sandbox.dir("repo")
    let git = try sandbox.dir(".git", in: repo)
    try sandbox.file("index", in: git)
    let deep = try sandbox.dir("src/deep", in: repo)
    XCTAssertEqual(
      RefreshTrigger.resolve(".git/index", from: deep)?.standardizedFileURL,
      git.appendingPathComponent("index").standardizedFileURL)
    let nested = try sandbox.dir(".git", in: try sandbox.dir("sub", in: repo))
    try sandbox.file("index", in: nested)
    XCTAssertEqual(
      RefreshTrigger.resolve(".git/index", from: nested.deletingLastPathComponent())?
        .standardizedFileURL,
      nested.appendingPathComponent("index").standardizedFileURL,
      "a nested repository is found first")
    XCTAssertNil(RefreshTrigger.resolve("no-such-file-\(UUID().uuidString)", from: deep))
    XCTAssertNil(
      RefreshTrigger.resolve("../index", from: deep), "an invalid entry resolves to nothing")
  }
}
