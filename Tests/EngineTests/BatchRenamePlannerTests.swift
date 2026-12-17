import XCTest

/// The planner is pure: items, rules and folder contents in, rows and the
/// order of renames out. No test here touches the disk.
final class BatchRenamePlannerTests: XCTestCase {
  private let folder = "/sandbox"
  private let date = Date(timeIntervalSince1970: 1_800_000_000)

  private func file(_ name: String, in parent: String? = nil) -> BatchRenameItem {
    BatchRenameItem(url: URL(fileURLWithPath: "\(parent ?? folder)/\(name)"), kind: .file)
  }

  private func plan(
    _ items: [BatchRenameItem], _ rules: [BatchRenameRule], others: [String] = [],
    caseSensitive: Bool = false
  ) -> BatchRenamePlan {
    let parents = Set(items.map(\.parentPath))
    var folders: [String: BatchRenameFolder] = [:]
    for parent in parents {
      let names = items.filter { $0.parentPath == parent }.map(\.name) + others
      folders[parent] = BatchRenameFolder(names: names, isCaseSensitive: caseSensitive)
    }
    return BatchRenamePlanner.plan(items, rules: rules, folders: folders, date: date)
  }

  private func names(_ plan: BatchRenamePlan) -> [String] { plan.rows.map(\.newName) }

  private func replace(_ find: String, _ with: String, regex: Bool = false) -> BatchRenameRule {
    .replaceText(find: find, replacement: with, isRegularExpression: regex)
  }

  /// Runs the steps on a model of the folder and fails when a step takes a
  /// name that is in use: the order must free every name before it is taken.
  private func simulate(
    _ plan: BatchRenamePlan, others: [String] = [], caseSensitive: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) -> [String] {
    let rules = BatchRenameFolder(names: [], isCaseSensitive: caseSensitive)
    var current = plan.rows.map(\.item.name)
    var taken = Set((current + others).map(rules.key))
    for step in plan.groups.flatMap({ $0 }) {
      let old = rules.key(current[step.row])
      let new = rules.key(step.name)
      XCTAssertTrue(
        new == old || !taken.contains(new), "\(step.name) is taken", file: file, line: line)
      taken.remove(old)
      taken.insert(new)
      current[step.row] = step.name
    }
    return current
  }

  // MARK: Modes

  func testReplaceTextActsOnTheNameWithoutItsExtension() {
    let result = plan([file("txt notes.txt"), file("other.md")], [replace("txt", "doc")])
    XCTAssertEqual(names(result), ["doc notes.txt", "other.md"])
    XCTAssertEqual(result.changedCount, 1)
    XCTAssertTrue(result.canRun)
  }

  func testAnEmptyFindChangesNothing() {
    let result = plan([file("a.txt"), file("b.txt")], [replace("", "x")])
    XCTAssertEqual(names(result), ["a.txt", "b.txt"])
    XCTAssertFalse(result.canRun, "nothing to rename")
  }

  func testRegularExpressionGroupsFillTheTemplate() {
    let result = plan(
      [file("IMG_0042.jpg"), file("IMG_7.jpg"), file("Other.jpg")],
      [replace(#"IMG_(\d+)"#, "Photo-$1", regex: true)])
    XCTAssertEqual(names(result), ["Photo-0042.jpg", "Photo-7.jpg", "Other.jpg"])
  }

  /// The replace that can be stopped writes what the system's own does:
  /// empty matches, anchors, groups and text outside the Basic Latin block.
  func testACancellableReplaceMatchesTheSystemsReplace() throws {
    let cases: [(pattern: String, template: String, text: String)] = [
      (#"IMG_(\d+)"#, "Photo-$1", "IMG_0042 and IMG_7"),
      ("x*", "-", "axbxx"),
      ("^", "> ", "name"),
      ("$", " <", "name"),
      ("(é+)", "[$1]", "café éé 🐆é"),
      ("q", "z", "no match here"),
      (#"(\w)(\w)"#, "$2$1", "abcd"),
    ]
    for (pattern, template, text) in cases {
      let expression = try NSRegularExpression(pattern: pattern)
      let expected = expression.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
      XCTAssertEqual(
        CompiledRenameRule.replacingMatches(of: expression, in: text, template: template),
        expected, pattern)
    }
  }

  /// A pattern that backtracks on every name would search one name for
  /// years; cancelling the task stops it within the deadline.
  func testCancellingStopsAPatternThatBacktracks() async throws {
    let expression = try NSRegularExpression(pattern: "(a+)+$")
    let name = String(repeating: "a", count: 64) + "!"
    let search = Task.detached {
      CompiledRenameRule.replacingMatches(of: expression, in: name, template: "b")
    }
    try await Task.sleep(for: .milliseconds(50))
    search.cancel()
    let stopped = expectation(description: "the search stops once cancelled")
    Task {
      _ = await search.value
      stopped.fulfill()
    }
    await fulfillment(of: [stopped], timeout: 5)
  }

  func testWithoutTheCheckboxAPatternIsPlainText() {
    let result = plan([file("a.b.c.txt"), file("abc.txt")], [replace(".", "-")])
    XCTAssertEqual(names(result), ["a-b-c.txt", "abc.txt"])
  }

  func testAnInvalidPatternDisablesRenameAndChangesNoRow() {
    let result = plan([file("a.txt"), file("b.txt")], [replace("(unclosed", "x", regex: true)])
    XCTAssertNotNil(result.ruleError)
    XCTAssertEqual(names(result), ["a.txt", "b.txt"])
    XCTAssertFalse(result.canRun)
  }

  func testAddTextBeforeOrAfterTheName() {
    let items = [file("a.txt"), file("b")]
    XCTAssertEqual(
      names(plan(items, [.addText("new ", position: .beforeName)])), ["new a.txt", "new b"])
    XCTAssertEqual(names(plan(items, [.addText("-1", position: .afterName)])), ["a-1.txt", "b-1"])
  }

  func testFormatNameAndCounterPadsToFiveDigits() {
    let items = (1...3).map { file("IMG_\($0).jpg") }
    let result = plan(
      items, [.format(.nameAndCounter, text: "Trip", position: .afterName, startNumber: 1)])
    XCTAssertEqual(names(result), ["Trip 00001.jpg", "Trip 00002.jpg", "Trip 00003.jpg"])
  }

  func testFormatNameAndIndexStartsWhereAsked() {
    let items = [file("x.png"), file("y.png")]
    let after = plan(
      items, [.format(.nameAndIndex, text: "Shot", position: .afterName, startNumber: 7)])
    XCTAssertEqual(names(after), ["Shot 7.png", "Shot 8.png"])
    let before = plan(
      items, [.format(.nameAndIndex, text: "Shot", position: .beforeName, startNumber: 0)])
    XCTAssertEqual(names(before), ["0 Shot.png", "1 Shot.png"])
    let named = plan(
      items, [.format(.nameAndIndex, text: "", position: .afterName, startNumber: 1)])
    XCTAssertEqual(names(named), ["x 1.png", "y 2.png"], "no text: the current name")
    let counted = plan(
      items, [.format(.nameAndCounter, text: "", position: .beforeName, startNumber: 1)])
    XCTAssertEqual(names(counted), ["00001 x.png", "00002 y.png"])
  }

  func testAStartNumberOutOfRangeIsClamped() {
    let items = [file("x.png"), file("y.png")]
    let negative = plan(
      items, [.format(.nameAndIndex, text: "N", position: .afterName, startNumber: -5)])
    XCTAssertEqual(names(negative), ["N 0.png", "N 1.png"])
    let huge = plan(
      items, [.format(.nameAndIndex, text: "N", position: .afterName, startNumber: Int.max)])
    XCTAssertEqual(huge.rows[1].newName, "N \(BatchRenamePlanner.maxStartNumber + 1).png")
  }

  func testFormatNameAndDateNumbersTheItemsThatWouldShareAName() {
    let stamp = BatchRenamePlanner.dateFormatter().string(from: date)
    let result = plan(
      [file("a.jpg"), file("b.jpg"), file("c.png")],
      [.format(.nameAndDate, text: "Trip", position: .afterName, startNumber: 1)])
    XCTAssertEqual(
      names(result), ["Trip \(stamp).jpg", "Trip \(stamp) 2.jpg", "Trip \(stamp).png"])
    XCTAssertFalse(stamp.contains(":"), "a colon cannot be in a name")
    XCTAssertTrue(result.canRun)
  }

  func testNameAndDateWithoutTextKeepsTheName() {
    let stamp = BatchRenamePlanner.dateFormatter().string(from: date)
    let items = [file("Untitled.txt"), file("Untitled 2.txt")]
    let after = plan(items, [.format(.nameAndDate, text: "", position: .afterName, startNumber: 1)])
    XCTAssertEqual(names(after), ["Untitled \(stamp).txt", "Untitled 2 \(stamp).txt"])
    let before = plan(
      items, [.format(.nameAndDate, text: "", position: .beforeName, startNumber: 1)])
    XCTAssertEqual(names(before), ["\(stamp) Untitled.txt", "\(stamp) Untitled 2.txt"])
  }

  func testChangeCaseLeavesTheExtension() {
    let items = [file("my photo.JPG"), file("README")]
    XCTAssertEqual(names(plan(items, [.changeCase(.uppercase)])), ["MY PHOTO.JPG", "README"])
    XCTAssertEqual(names(plan(items, [.changeCase(.lowercase)])), ["my photo.JPG", "readme"])
    XCTAssertEqual(names(plan(items, [.changeCase(.titleCase)])), ["My Photo.JPG", "Readme"])
  }

  func testRulesApplyInOrder() {
    let result = plan(
      [file("img_1.jpg"), file("img_2.jpg")],
      [replace("img_", ""), .addText("Photo ", position: .beforeName), .changeCase(.uppercase)])
    XCTAssertEqual(names(result), ["PHOTO 1.jpg", "PHOTO 2.jpg"])
  }

  // MARK: What is renamed

  func testFoldersRenameTheirWholeNameAndPackagesKeepTheirExtension() {
    let parent = URL(fileURLWithPath: folder)
    let items = [
      BatchRenameItem(url: parent.appendingPathComponent("Photos.2024"), kind: .folder),
      BatchRenameItem(url: parent.appendingPathComponent("Tool.app"), kind: .package),
      file("Makefile"), file(".bashrc"), file("archive.tar.gz"),
    ]
    XCTAssertEqual(
      names(plan(items, [.addText("-x", position: .afterName)])),
      ["Photos.2024-x", "Tool-x.app", "Makefile-x", ".bashrc-x", "archive.tar-x.gz"])
  }

  // MARK: Names that cannot be used

  func testSlashAndColonAreRefused() {
    let result = plan(
      [file("a.txt"), file("b.txt"), file("c.txt")],
      [replace("a", "x/y"), replace("b", "x:y")])
    XCTAssertEqual(result.rows[0].issue, .forbiddenCharacter("/"))
    XCTAssertEqual(result.rows[1].issue, .forbiddenCharacter(":"))
    XCTAssertNil(result.rows[2].issue)
    XCTAssertFalse(result.canRun)
    XCTAssertTrue(result.groups.isEmpty, "no order while any row is red")
  }

  func testAnEmptiedNameIsRefusedAndShownWithItsExtension() {
    let result = plan([file("Photo.jpg"), file("Photo")], [replace("Photo", "")])
    XCTAssertEqual(result.rows[0].newName, ".jpg")
    XCTAssertEqual(result.rows[0].issue, .emptyName)
    XCTAssertEqual(result.rows[1].newName, "")
    XCTAssertEqual(result.rows[1].issue, .emptyName)
    let spaces = plan([file("Photo.jpg"), file("b.jpg")], [replace("Photo", "  ")])
    XCTAssertEqual(spaces.rows[0].issue, .emptyName, "only spaces left")
  }

  func testALeadingDotIsRefusedUnlessTheItemWasHiddenAlready() {
    let result = plan(
      [file("notes.txt"), file(".profile"), file("x.txt")],
      [.addText(".", position: .beforeName)])
    XCTAssertEqual(result.rows[0].issue, .leadingDot)
    XCTAssertNil(result.rows[1].issue, "a hidden item stays hidden")
    let dots = plan([file("a"), file("b")], [replace("a", "."), replace("b", "..")])
    XCTAssertEqual(dots.rows.map(\.issue), [.leadingDot, .leadingDot])
  }

  /// Names reach the planner decomposed (URL paths are NFD: é is 3 bytes
  /// there); the limit counts them composed (2 bytes).
  func testTheByteLimitCountsComposedUTF8() {
    let stem = String(repeating: "é", count: 125)  // 250 bytes
    let fits = plan([file(stem + ".txt"), file("b.txt")], [.addText("1", position: .afterName)])
    XCTAssertNil(fits.rows[0].issue, "251 + 4 = 255 bytes")
    let over = plan([file(stem + ".txt"), file("b.txt")], [.addText("ü", position: .afterName)])
    XCTAssertEqual(over.rows[0].issue, .tooLong, "252 + 4 = 256 bytes")
  }

  func testLeadingAndTrailingSpacesAreTrimmedAsInTheInlineRename() {
    let result = plan([file("a.txt"), file("b")], [.addText(" ", position: .beforeName)])
    XCTAssertEqual(names(result), ["a.txt", "b"], "a space in front only, trimmed away")
  }

  // MARK: Collisions

  func testTwoItemsGettingOneNameAreBothRed() {
    let result = plan(
      [file("a1.txt"), file("a2.txt"), file("b.txt")], [replace(#"\d"#, "", regex: true)])
    XCTAssertEqual(result.rows.map(\.issue), [.duplicateInBatch, .duplicateInBatch, nil])
  }

  func testANameTakenOutsideTheBatchIsRed() {
    let result = plan([file("a.txt"), file("b.txt")], [replace("a", "c")], others: ["c.txt"])
    XCTAssertEqual(result.rows[0].issue, .existingItem)
  }

  func testAnItemThatKeepsItsNameStillHoldsIt() {
    let result = plan([file("a.txt"), file("ab.txt")], [replace("b", "")])
    XCTAssertEqual(result.rows[1].newName, "a.txt")
    XCTAssertEqual(result.rows[1].issue, .existingItem)
  }

  func testCaseCollidesOnlyWhereTheVolumeIgnoresIt() {
    let insensitive = plan(
      [file("x.txt"), file("y.txt")], [replace("x", "README")], others: ["readme.txt"])
    XCTAssertEqual(insensitive.rows[0].issue, .existingItem)
    let sensitive = plan(
      [file("x.txt"), file("y.txt")], [replace("x", "README")], others: ["readme.txt"],
      caseSensitive: true)
    XCTAssertNil(sensitive.rows[0].issue)
  }

  func testUnicodeFormsCollideOnEveryVolume() {
    let nfd = "cafe\u{301}.txt"
    let result = plan(
      [file("x.txt"), file("y.txt")], [replace("x", "caf\u{e9}")], others: [nfd],
      caseSensitive: true)
    XCTAssertEqual(result.rows[0].issue, .existingItem)
  }

  func testNamesCollideOnlyWithinTheirFolder() {
    let result = plan(
      [file("a.txt", in: "/one"), file("b.txt", in: "/two")], [replace(#"^."#, "c", regex: true)])
    XCTAssertEqual(names(result), ["c.txt", "c.txt"])
    XCTAssertTrue(result.canRun)
  }

  // MARK: Order

  func testACaseOnlyRenameGoesStraight() {
    let result = plan([file("a.txt"), file("b.txt")], [.changeCase(.uppercase)])
    XCTAssertTrue(result.canRun)
    XCTAssertFalse(result.groups.flatMap { $0 }.contains(where: \.isTemporary))
    XCTAssertEqual(simulate(result), ["A.txt", "B.txt"])
  }

  func testASwapGoesThroughOneVisibleTemporaryName() {
    let result = plan(
      [file("1-2.txt"), file("2-1.txt")], [replace(#"(\d)-(\d)"#, "$2-$1", regex: true)])
    XCTAssertTrue(result.canRun, "no red rows")
    XCTAssertEqual(result.groups.count, 1, "one group: Cancel never splits a swap")
    let temporaries = result.groups.flatMap { $0 }.filter(\.isTemporary)
    XCTAssertEqual(temporaries.map(\.name), ["1-2.txt.ocelot-renaming"])
    XCTAssertEqual(simulate(result), ["2-1.txt", "1-2.txt"])
  }

  func testAChainRunsFromItsFreeEndWithoutATemporaryName() {
    let result = plan(
      [file("File 1.txt"), file("File 2.txt"), file("File 3.txt")],
      [.format(.nameAndIndex, text: "File", position: .afterName, startNumber: 2)])
    XCTAssertTrue(result.canRun)
    XCTAssertFalse(result.groups.flatMap { $0 }.contains(where: \.isTemporary))
    XCTAssertEqual(
      result.groups.flatMap { $0 }.map(\.name), ["File 4.txt", "File 3.txt", "File 2.txt"])
    XCTAssertEqual(simulate(result), ["File 2.txt", "File 3.txt", "File 4.txt"])
  }

  func testACycleOfThreeNeedsOneTemporaryName() {
    let result = plan(
      [file("File 3.txt"), file("File 1.txt"), file("File 2.txt")],
      [.format(.nameAndIndex, text: "File", position: .afterName, startNumber: 1)])
    XCTAssertTrue(result.canRun)
    XCTAssertEqual(result.groups.flatMap { $0 }.filter(\.isTemporary).count, 1)
    XCTAssertEqual(simulate(result), ["File 1.txt", "File 2.txt", "File 3.txt"])
  }

  func testACaseOnlySwapIsACycleOnACaseInsensitiveVolume() {
    let result = plan([file("a.txt"), file("b.txt")], [replace("a", "B"), replace("b", "A")])
    XCTAssertEqual(names(result), ["B.txt", "A.txt"])
    XCTAssertTrue(result.canRun)
    XCTAssertEqual(result.groups.flatMap { $0 }.filter(\.isTemporary).count, 1)
    XCTAssertEqual(simulate(result), ["B.txt", "A.txt"])
  }

  func testDeeperFoldersRenameFirst() {
    let items = [
      BatchRenameItem(url: URL(fileURLWithPath: "/top/sub"), kind: .folder),
      file("inner.txt", in: "/top/sub"),
    ]
    let result = plan(items, [.addText("-x", position: .afterName)])
    XCTAssertEqual(result.groups.flatMap { $0 }.map(\.row), [1, 0], "the file before its folder")
  }

  func testFoldersOfOneDepthRenameInBatchOrder() {
    let items = ["/b", "/a", "/c"].map { file("x.txt", in: $0) }
    for _ in 0..<5 {
      let result = plan(items, [.addText("-1", position: .afterName)])
      XCTAssertEqual(result.groups.flatMap { $0 }.map(\.row), [0, 1, 2])
    }
  }

  func testUnchangedItemsGetNoStep() {
    let result = plan([file("a.txt"), file("b.txt")], [replace("a", "c")])
    XCTAssertEqual(result.groups.flatMap { $0 }.map(\.row), [0])
  }

  func testAnItemKeptByTheUserKeepsItsNameAndItsNumber() {
    let items = [file("x.txt"), file("y.txt")]
    let folders = [
      "/sandbox": BatchRenameFolder(names: ["x.txt", "y.txt"], isCaseSensitive: false)
    ]
    let rule = BatchRenameRule.format(
      .nameAndIndex, text: "N", position: .afterName, startNumber: 1)
    let result = BatchRenamePlanner.plan(
      items, rules: [rule], folders: folders, date: date, keepingNames: [items[0].url])
    XCTAssertEqual(names(result), ["x.txt", "N 2.txt"])
  }

  // MARK: Temporary names

  func testTheTemporaryNameIsVisibleAndHoldsTheOldName() {
    let name = BatchRenamePlanner.temporaryName(for: "Report.pdf") { _ in false }
    XCTAssertEqual(name, "Report.pdf.ocelot-renaming")
    let dotted = BatchRenamePlanner.temporaryName(for: ".env") { _ in false }
    XCTAssertEqual(dotted, "env.ocelot-renaming", "never hidden")
  }

  func testATakenTemporaryNameGetsACounter() {
    let taken: Set<String> = ["a.txt.ocelot-renaming", "a.txt 2.ocelot-renaming"]
    let name = BatchRenamePlanner.temporaryName(for: "a.txt") { taken.contains($0) }
    XCTAssertEqual(name, "a.txt 3.ocelot-renaming")
  }

  func testALongTemporaryNameGivesUpTheEndOfTheOldName() {
    let old = String(repeating: "é", count: 120) + ".txt"  // 244 bytes
    let name = BatchRenamePlanner.temporaryName(for: old) { _ in false }
    XCTAssertEqual(composedByteCount(name), 254, "119 × é and the suffix")
    XCTAssertTrue(name.hasSuffix(BatchRenamePlanner.temporarySuffix))
    XCTAssertTrue(name.hasPrefix(String(repeating: "é", count: 119)))
    let counted = BatchRenamePlanner.temporaryName(for: old) { $0 == name }
    XCTAssertLessThanOrEqual(composedByteCount(counted), KeepBothNamer.maxNameBytes)
    XCTAssertNotEqual(counted, name)
  }

  func testTheTemporaryNameNeverTakesANameInTheFolder() {
    let result = plan(
      [file("1-2.txt"), file("2-1.txt")], [replace(#"(\d)-(\d)"#, "$2-$1", regex: true)],
      others: ["1-2.txt.ocelot-renaming"])
    let temporary = result.groups.flatMap { $0 }.first(where: \.isTemporary)
    XCTAssertEqual(temporary?.name, "1-2.txt 2.ocelot-renaming")
  }

  // MARK: Limits

  func testTheSheetTakesAtMostTheItemLimit() {
    let items = (0...BatchRenamePlanner.maxItems).map { file("f\($0).txt") }
    let result = BatchRenamePlanner.plan(
      items, rules: [.addText("x", position: .afterName)], folders: [:], date: date)
    XCTAssertNotNil(result.ruleError)
    XCTAssertTrue(result.rows.isEmpty)
    XCTAssertFalse(result.canRun)
    let atLimit = Array(items.dropLast())
    XCTAssertTrue(
      BatchRenamePlanner.plan(
        atLimit, rules: [.addText("x", position: .afterName)], folders: [:], date: date
      ).canRun)
  }
}
