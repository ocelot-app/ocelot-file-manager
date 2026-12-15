import XCTest

/// Tag names, suggestions and recent tags in Properties.
final class TagEditingTests: XCTestCase {
  func testNamesAreTrimmedAndBadOnesRefused() {
    XCTAssertEqual(TagEditing.validName("  project  "), "project")
    XCTAssertNil(TagEditing.validName("   "))
    XCTAssertNil(
      TagEditing.validName("two\nlines"), "a newline would read as a colour in the tag attribute")
    XCTAssertNil(TagEditing.validName(String(repeating: "x", count: TagEditing.maxNameLength + 1)))
    XCTAssertEqual(
      TagEditing.validName(String(repeating: "x", count: TagEditing.maxNameLength))?.count,
      TagEditing.maxNameLength)
  }

  func testSuggestionsPutRecentFirstAndLeaveOutWhatIsAlreadySet() {
    let found = TagEditing.suggestions(
      query: "", recent: ["work", "Draft"], listed: ["archive", "WORK", "Red", "draft"],
      set: ["Draft"])
    XCTAssertEqual(
      found, ["work", "archive"], "recent first, each name once, set and colour tags left out")
    XCTAssertEqual(
      TagEditing.suggestions(query: "AR", recent: ["work"], listed: ["archive", "car"], set: []),
      ["archive", "car"], "case-insensitive, anywhere in the name")
  }

  func testRecentTagsStayShortAndMostRecentFirst() {
    var recent: [String] = []
    for index in 0..<(TagEditing.maxRecent + 5) {
      recent = TagEditing.remembering("t\(index)", in: recent)
    }
    XCTAssertEqual(recent.count, TagEditing.maxRecent)
    XCTAssertEqual(recent.first, "t\(TagEditing.maxRecent + 4)")
    recent = TagEditing.remembering("T3", in: ["t1", "t3", "t2"])
    XCTAssertEqual(recent, ["T3", "t1", "t2"], "used again: moved to the front, not duplicated")
  }

  func testARecentTagCanBeForgottenWhileFilesKeepIt() {
    let recent = ["work", "Draft", "archive"]
    XCTAssertEqual(
      TagEditing.forgetting("DRAFT", in: recent), ["work", "archive"], "any letter case")
    XCTAssertTrue(TagEditing.contains("Work", in: recent))
    XCTAssertFalse(TagEditing.contains("misc", in: recent))
    let suggested = TagEditing.suggestions(
      query: "", recent: TagEditing.forgetting("work", in: recent),
      listed: ["work"], set: [])
    XCTAssertTrue(
      suggested.contains("work"), "a tag files in the folder still carry stays suggested")
  }

  func testTheTagsColumnLeavesColourTagsToTheDots() {
    XCTAssertEqual(
      FinderTags.textTags(["Red", "Project X", "blue", "Важное"]), ["Project X", "Важное"])
    XCTAssertEqual(FinderTags.colourTags(["Red", "Project X", "GRAY"]), ["Red", "GRAY"])
    XCTAssertEqual(
      TagColors.colorTags(["project", "Red", "Важное", "blue"]), ["Red", "blue"],
      "the dots in the main window show the same colour tags")
    XCTAssertEqual(TagService.standardTags, FinderTags.colourNames, "one list of colour names")
  }

}
