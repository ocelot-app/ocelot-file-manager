import XCTest

/// Adversarial and boundary inputs for the Engine: symlinks in the wrong place,
/// unreadable children, names at the limits, cancellation mid-flight. Each test
/// states the failure it guards against.
final class EngineEdgeCaseTests: XCTestCase {
  var sandbox: Sandbox!
  var restorePermissions: [URL] = []
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() {
    for url in restorePermissions {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    sandbox.tearDown()
  }

  private func lock(_ url: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
    restorePermissions.append(url)
  }

  // MARK: Self-transfer guards

  func testScannerRejectsCopyIntoItselfThroughASymlink() throws {
    let source = try sandbox.dir("source")
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    let destination = link.appendingPathComponent("inside")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)

    let plan = scanner.scan(kind: .copy, sources: [source], destination: destination)
    XCTAssertTrue(plan.steps.isEmpty && plan.conflicts.isEmpty)
    XCTAssertEqual(
      plan.rejected.count, 1, "/link/inside IS /source/inside: a copy would recurse forever")

    XCTAssertThrowsError(try ops.copy([source], into: destination)) { error in
      guard case FileOperationError.partialCopy(_, _, let reason)? = error as? FileOperationError
      else { return XCTFail("\(error)") }
      XCTAssertTrue(reason.contains("inside"))
    }
  }

  func testMovingASymlinkItselfIsNotMovingItsTarget() throws {
    let target = try sandbox.dir("target")
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    // Moving the link INTO its own target must be allowed: the link is a tiny file.
    let plan = scanner.scan(kind: .move, sources: [link], destination: target)
    XCTAssertEqual(plan.steps.count, 1)
    XCTAssertTrue(plan.rejected.isEmpty)
  }

  func testDanglingSymlinkAtTheTargetNameCountsAsAConflict() throws {
    let destination = try sandbox.dir("dest")
    let source = try sandbox.file("f.txt", bytes: 1)
    let dangling = destination.appendingPathComponent("f.txt")
    try FileManager.default.createSymbolicLink(
      at: dangling, withDestinationURL: sandbox.root.appendingPathComponent("nowhere"))

    let plan = scanner.scan(kind: .copy, sources: [source], destination: destination)
    XCTAssertEqual(
      plan.conflicts.count, 1,
      "fileExists follows the link and says 'missing'; the name is still taken")
    XCTAssertTrue(plan.steps.isEmpty)
  }

  // MARK: Merge resilience

  func testMergeRecordsAnUnreadableChildAndStillTransfersTheOthers() async throws {
    let source = try sandbox.dir("src")
    let destination = try sandbox.dir("dst")
    let sourceSub = try sandbox.dir("sub", in: source)
    try sandbox.dir("sub", in: destination)  // both folders → merge
    try sandbox.file("ok.txt", bytes: 1, in: sourceSub)
    let locked = try sandbox.dir("locked", in: sourceSub)
    // forces a nested merge
    try sandbox.dir("locked", in: destination.appendingPathComponent("sub"))
    try lock(locked)

    let plan = scanner.scan(
      kind: .copy, sources: [source.appendingPathComponent("sub")], destination: destination)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await engine.execute(
      plan: plan, resolutions: [conflict.id: .merge], mergePolicy: .skip
    ) { _ in }
    XCTAssertEqual(
      record.failures.map(\.source.lastPathComponent), ["locked"],
      "exactly the unreadable child fails")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: destination.appendingPathComponent("sub/ok.txt").path),
      "the sibling after the failure is still copied")
    XCTAssertFalse(record.cancelled)
  }

  func testCopyCancelledMidwayReportsPartialAndKeepsTheTopLevelForUndo() async throws {
    let source = try sandbox.dir("big")
    for index in 0..<400 { try sandbox.file("f\(index).txt", bytes: 1, in: source) }
    let destination = try sandbox.dir("dst")
    let plan = scanner.scan(kind: .copy, sources: [source], destination: destination)
    let engine = self.engine
    let task = Task.detached {
      try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { progress in
        if progress.done == 5 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    let record = try await task.value
    XCTAssertTrue(record.cancelled)
    XCTAssertEqual(
      record.created.map(\.url.lastPathComponent), ["big"],
      "the partial folder is recorded so undo can trash it")
    let copied = try FileManager.default.contentsOfDirectory(
      atPath: destination.appendingPathComponent("big").path
    ).count
    XCTAssertLessThan(copied, 400)
  }

  // MARK: Undo at the limits

  func testUndoOfACopyWhoseItemAlreadyVanishedIsPartial() throws {
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    let created = try ops.copy([a, b], into: try sandbox.dir("dst"))
    try FileManager.default.removeItem(at: created[1])  // the user deleted b's copy meanwhile

    let records = created.map(CreatedRecord.of)
    XCTAssertThrowsError(try UndoStack.applyInverse(of: .copy(created: records), using: ops)) {
      error in
      guard case UndoError.partial(let inverse, _, let failed, _)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertEqual(failed, created[1])
      guard case .trash(let records)? = inverse else {
        return XCTFail("the inverse covers the copy that was trashed")
      }
      XCTAssertEqual(records.map(\.original), [created[0]])
    }
  }

  // MARK: Names and queries at the limits

  func testRenameRejectsSeparatorsDotsAndSurroundingWhitespace() throws {
    let file = try sandbox.file("a.txt", bytes: 1)
    for bad in ["", " ", "a/b", ".", "..", " a.txt", "a.txt\n"] {
      XCTAssertThrowsError(try ops.rename(file, to: bad), "'\(bad)' must be refused")
    }
    XCTAssertNoThrow(
      try ops.rename(file, to: "a:b.txt"),
      "':' is legal in POSIX names (the system shows it as '/')")
  }

  func testOverlongRegexFallsBackToPlainText() {
    let pattern = String(repeating: "(a|a)", count: 100) + "*b"
    let query = SearchQuery(text: pattern, matchMode: .regex)
    let matcher = SearchMatcher(query: query)
    XCTAssertTrue(
      matcher.usesLiteralFallback,
      "a pattern this long is not a file-name search")
    XCTAssertFalse(matcher.matchesName("b"))
  }

  func testPrefixParsingEdgeCases() {
    let upper = SearchParsedText.parse("NAME:Report CONTENT:total", field: .name)
    XCTAssertEqual(upper.name, "Report")
    XCTAssertEqual(upper.content, "total", "prefixes are case-insensitive")
    XCTAssertTrue(upper.explicitName && upper.explicitContent)

    let bare = SearchParsedText.parse("name:", field: .contents)
    XCTAssertEqual(bare.name, "")
    XCTAssertTrue(bare.explicitName, "an empty prefix still pins the side")

    let unbalanced = SearchParsedText.parse("content:\"invoice total", field: .name)
    XCTAssertEqual(
      unbalanced.content, "invoice total", "an unclosed quote runs to the end instead of throwing")
  }

  // MARK: Walk resilience

  func testWalkSkipsUnreadableSubfoldersButReportsAnUnreadableRoot() throws {
    let root = try sandbox.dir("root")
    try sandbox.file("hit.txt", bytes: 1, in: root)
    let locked = try sandbox.dir("locked", in: root)
    try lock(locked)
    var names: [String] = []
    try SearchEngine.walk(
      query: SearchQuery(text: ".txt"), root: root, includeHidden: false, batchSize: 10,
      emit: { names += $0.map(\.name) })
    XCTAssertEqual(names, ["hit.txt"], "an unreadable subfolder is skipped silently")
    XCTAssertThrowsError(
      try SearchEngine.walk(
        query: SearchQuery(text: "x"), root: locked, includeHidden: false,
        batchSize: 10, emit: { _ in }),
      "an unreadable root is the user's folder: its error must surface")
  }
}
