import XCTest

final class NameDirectionTests: XCTestCase {
  /// Only the two overriding characters get a marker; everything else in the
  /// name, Arabic and Hebrew included, stays as it is.
  func testNamesWithADirectionOverrideAreMarkedAndOthersAreNot() {
    let spoof = "photo\u{202E}gpj.app"
    XCTAssertTrue(NameDirection.hasOverride(spoof))
    XCTAssertEqual(
      NameDirection.parts(of: spoof), [.text("photo"), .marker("RLO"), .text("gpj.app")])
    XCTAssertEqual(NameDirection.plain(spoof), "photo[RLO]gpj.app", "the real ending shows")
    XCTAssertEqual(NameDirection.plain("a\u{202D}b"), "a[LRO]b")
    for ordinary in ["تقرير.pdf", "תיקייה", "a\u{202B}b", "a\u{200F}b", "report.pdf"] {
      XCTAssertFalse(NameDirection.hasOverride(ordinary), ordinary)
      XCTAssertEqual(NameDirection.plain(ordinary), ordinary)
    }
  }

  /// Control characters in a name are drawn as their symbols, on one line;
  /// the folder-icon file is "Icon" + CR.
  func testControlCharactersInANameAreShownAsSymbols() {
    XCTAssertEqual(NameDirection.plain("Icon\r"), "Icon\u{240D}")
    XCTAssertEqual(NameDirection.plain("a\tb\u{7F}"), "a\u{2409}b\u{2421}")
    XCTAssertEqual(NameDirection.plain("\u{0}"), "\u{2400}")
    XCTAssertEqual(NameDirection.plain("Ordinary name.txt"), "Ordinary name.txt")
    XCTAssertEqual(NameDirection.isolated("Icon\r"), "Icon\u{240D}")
    XCTAssertEqual(
      NameDirection.parts(of: "x\r\u{202E}y"), [.text("x\u{240D}"), .marker("RLO"), .text("y")])
    XCTAssertEqual(NameDirection.plain("é\u{301}"), "é\u{301}", "combining marks are not controls")
  }

  /// Inside a sentence a right-to-left or overriding name is isolated, so it
  /// cannot reorder the words around it; a Latin name is left untouched.
  func testNamesInSentencesAreIsolatedOnlyWhenTheyCouldReorderThem() {
    XCTAssertEqual(NameDirection.isolated("report.pdf"), "report.pdf")
    XCTAssertEqual(NameDirection.isolated("تقرير"), "\u{2068}تقرير\u{2069}")
    XCTAssertEqual(NameDirection.isolated("a\u{202E}b"), "\u{2068}a\u{202E}b\u{2069}")
  }
}
