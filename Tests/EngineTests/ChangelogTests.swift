import XCTest

final class ChangelogTests: XCTestCase {
  private let file = """
    # Changelog

    Text under the title is not a section.

    ## Unreleased

    - Work in progress.

    ## 1.2.0 — 2026-12-01

    - The first entry is wrapped
      over two lines.
    - The second one names `a file`.

    A line of its own.

    ## 1.1.0

    - An older entry.
    """

  func testSectionsAndWrappedEntries() {
    let sections = Changelog.sections(in: file)
    XCTAssertEqual(sections.map(\.title), ["Unreleased", "1.2.0 — 2026-12-01", "1.1.0"])
    XCTAssertEqual(
      sections[1].entries,
      [
        "The first entry is wrapped over two lines.", "The second one names `a file`.",
        "A line of its own.",
      ])
  }

  func testAReleaseShowsItsOwnSectionAndOlderOnes() {
    XCTAssertEqual(
      Changelog.whatsNew(in: file, version: "1.2.0").map(\.title),
      ["1.2.0 — 2026-12-01", "1.1.0"], "unreleased notes stay out of a released build")
    XCTAssertEqual(Changelog.whatsNew(in: file, version: "1.1.0").map(\.title), ["1.1.0"])
  }

  func testABuildWithoutASectionShowsEverything() {
    XCTAssertEqual(Changelog.whatsNew(in: file, version: "1.3.0").count, 3)
  }

  func testAVersionMatchesWholeNotAsAPrefix() {
    XCTAssertEqual(Changelog.whatsNew(in: file, version: "1.2").count, 3)
  }

  func testAnEntryWithoutAnEntryAboveDoesNotCrash() {
    XCTAssertEqual(
      Changelog.sections(in: "## 1.0\n  indented first line\n- next").first?.entries,
      ["indented first line", "next"])
  }

  func testEmptyAndHeadingOnlyFiles() {
    XCTAssertEqual(Changelog.sections(in: ""), [])
    XCTAssertEqual(Changelog.sections(in: "# Changelog\n\ntext"), [])
    XCTAssertEqual(Changelog.sections(in: "## 1.0"), [ChangelogSection(title: "1.0", entries: [])])
  }
}
