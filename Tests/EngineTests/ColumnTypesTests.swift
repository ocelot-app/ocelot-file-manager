import XCTest

/// Typed plugin columns and the listing's optional modes.
final class ColumnTypesTests: XCTestCase {
  func testValuesBecomeTheDeclaredTypeOrAreRefused() {
    XCTAssertEqual(ColumnValue.text("12").typed(as: .number), .number(12))
    XCTAssertEqual(ColumnValue.text("2.5").typed(as: .size), .number(2.5))
    XCTAssertNil(ColumnValue.text("-1").typed(as: .size), "a negative size is not a size")
    XCTAssertNil(ColumnValue.text("abc").typed(as: .number), "never guessed")
    XCTAssertNil(ColumnValue.text("inf").typed(as: .number))
    XCTAssertNil(ColumnValue.badge(symbol: "x", colorName: "red").typed(as: .number))
    var noon = DateComponents(
      calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "UTC"),
      year: 2026, month: 10, day: 15, hour: 12)
    noon.minute = 0
    XCTAssertEqual(
      ColumnValue.text("2026-10-15T12:00:00Z").typed(as: .date), noon.date.map(ColumnValue.date))
    XCTAssertNotNil(
      ColumnValue.text("2026-10-15T12:00:00.250Z").typed(as: .date), "fractional seconds")
    XCTAssertNotNil(ColumnValue.text("2026-10-15").typed(as: .date), "a plain date")
    XCTAssertNil(ColumnValue.text("15.10.2026").typed(as: .date), "not ISO-8601")
    XCTAssertEqual(
      ColumnValue.text("anything").typed(as: .text), .text("anything"),
      "text columns behave as in 1.0")
    XCTAssertEqual(
      ColumnValue.badge(symbol: "x", colorName: "red").typed(as: .text),
      .badge(symbol: "x", colorName: "red"))
    XCTAssertNil(ColumnValue.text("x").typed(as: .badge))
    XCTAssertEqual(
      ColumnValue.empty.typed(as: .date), .empty, "an empty cell is fine in any column")
  }

  func testNumbersAndDatesSortByValueTextLikeNames() {
    XCTAssertEqual(
      ColumnValue.number(9).compare(.number(10)), .orderedAscending, "not \"10\" < \"9\"")
    XCTAssertEqual(
      ColumnValue.date(Date(timeIntervalSince1970: 2)).compare(
        .date(Date(timeIntervalSince1970: 1))), .orderedDescending)
    XCTAssertEqual(ColumnValue.text("file2").compare(.text("file10")), .orderedAscending)
  }

  func testTypedValuesSurviveTheCacheCoding() throws {
    for value in [
      ColumnValue.number(3.5), .date(Date(timeIntervalSince1970: 100)), .text("t"), .empty,
      .badge(symbol: "star.fill", colorName: "accent"),
    ] {
      let data = try JSONEncoder().encode(value)
      XCTAssertEqual(try JSONDecoder().decode(ColumnValue.self, from: data), value)
    }
  }

  func testColumnSpecTypeAndDefaultVisibility() throws {
    let plain = try JSONDecoder().decode(
      ColumnSpec.self, from: Data(#"{"id":"a","title":"A"}"#.utf8))
    XCTAssertEqual(plain.type, .text, "1.0 manifests keep working")
    XCTAssertTrue(plain.defaultVisible)
    let typed = try JSONDecoder().decode(
      ColumnSpec.self,
      from: Data(#"{"id":"a","title":"A","type":"size","defaultVisible":false}"#.utf8))
    XCTAssertEqual(typed.type, .size)
    XCTAssertFalse(typed.defaultVisible)
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        ColumnSpec.self, from: Data(#"{"id":"a","title":"A","type":"color"}"#.utf8)),
      "an unknown type fails the manifest instead of showing values wrongly")
  }

  func testModesAreReadOnlyWhenAsked() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OcelotTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("f.txt")
    try Data().write(to: file)
    XCTAssertEqual(lchmod(file.path, 0o640), 0)
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("link").path, withDestinationPath: "f.txt")

    let plain = try DirectoryLoader.listingSync(root, includeHidden: false)
    XCTAssertTrue(
      plain.items.allSatisfy { $0.posixMode == nil }, "no lstat per entry unless a column shows it")
    let withModes = try DirectoryLoader.listingSync(
      root, includeHidden: false, options: ListingOptions(includeModes: true))
    let byName = Dictionary(uniqueKeysWithValues: withModes.items.map { ($0.name, $0) })
    XCTAssertEqual(byName["f.txt"]?.posixMode, 0o640)
    XCTAssertEqual(byName["link"]?.posixMode, 0o755, "a link's own bits, not its target's")
    XCTAssertEqual(byName["f.txt"]?.withTags(["Red"]).posixMode, 0o640, "copies keep the mode")
    XCTAssertNil(byName["f.txt"]?.details.owner, "only what was asked for is read")

    let everything = ListingOptions(
      includeModes: true, includeOwners: true, includeAddedDates: true, includeAccessDates: true)
    let full = try DirectoryLoader.listingSync(root, includeHidden: false, options: everything)
    let details = try XCTUnwrap(full.items.first { $0.name == "f.txt" }?.details)
    XCTAssertEqual(details.owner, NSUserName())
    XCTAssertEqual(details.posixMode, 0o640)
    XCTAssertNotNil(details.added)
    XCTAssertNotNil(details.accessed)
  }
}
