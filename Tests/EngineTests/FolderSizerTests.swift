import XCTest

/// The getattrlistbulk walk: same numbers as Foundation's enumerator, never
/// follows links, packages count as files, budgets give lower bounds.
final class FolderSizerTests: XCTestCase {
  var sandbox: Sandbox!
  var locked: [URL] = []
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() {
    for url in locked {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    sandbox.tearDown()
  }

  /// The previous implementation, kept here as the reference.
  private func referenceBytes(_ url: URL) -> Int64 {
    var bytes: Int64 = 0
    let keys: [URLResourceKey] = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
    else { return 0 }
    for case let child as URL in enumerator {
      guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isDirectory != true
      else { continue }
      bytes += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
    }
    return bytes
  }

  private func tree() throws -> URL {
    let root = try sandbox.dir("tree")
    try sandbox.file("a.bin", bytes: 10_000, in: root)
    let sub = try sandbox.dir("sub", in: root)
    try sandbox.file("b.bin", bytes: 70_000, in: sub)
    let deep = try sandbox.dir("deep", in: sub)
    try sandbox.file("c.bin", bytes: 5, in: deep)
    try sandbox.file("caf\u{E9} \u{1F600}.txt", bytes: 123, in: deep)
    return root
  }

  func testTotalsMatchTheFoundationEnumerator() throws {
    let root = try tree()
    let result = FolderSizer.walkSync(root).total
    XCTAssertEqual(result.bytes, referenceBytes(root))
    XCTAssertEqual(result.files, 4)
    XCTAssertEqual(result.folders, 2)
    XCTAssertTrue(result.complete)
  }

  func testSubfoldersNearTheRootGetTheirOwnTotals() throws {
    let root = try tree()
    let level3 = try sandbox.dir("l3", in: root.appendingPathComponent("sub/deep"))
    try sandbox.file("x", bytes: 1, in: level3)
    let outcome = FolderSizer.walkSync(root)
    let byPath = Dictionary(uniqueKeysWithValues: outcome.subtotals.map { ($0.path, $0.result) })
    XCTAssertEqual(byPath[root.appendingPathComponent("sub").path]?.files, 4)
    XCTAssertEqual(byPath[root.appendingPathComponent("sub/deep").path]?.files, 3)
    XCTAssertNil(byPath[level3.path], "deeper than recordDepth: folded into the totals only")
    let deepURL = root.appendingPathComponent("sub/deep")
    XCTAssertEqual(byPath[deepURL.path]?.bytes, referenceBytes(deepURL))
    let mtime = try XCTUnwrap(outcome.subtotals.first { $0.path == deepURL.path }?.mtime)
    let actual = try XCTUnwrap(
      try deepURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    XCTAssertEqual(
      mtime, actual.timeIntervalSinceReferenceDate, accuracy: 0.001,
      "the subtotal carries the folder's own date, so the cache can validate it later")
  }

  func testLinksAreCountedNotFollowedAndPackagesAreFiles() throws {
    let root = try sandbox.dir("root")
    let big = try sandbox.dir("big")
    try sandbox.file("huge", bytes: 500_000, in: big)
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("toBig").path, withDestinationPath: big.path)
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("loop").path, withDestinationPath: "..")
    let app = try sandbox.dir("Thing.app", in: root)
    let contents = try sandbox.dir("Contents", in: app)
    try sandbox.file("binary", bytes: 40_000, in: contents)

    let result = FolderSizer.walkSync(root).total
    XCTAssertLessThan(result.bytes, 500_000, "the link is counted, the target is not")
    XCTAssertEqual(result.folders, 0, "the package is not a folder…")
    XCTAssertEqual(result.files, 3, "…but one file, next to the two links")
    XCTAssertGreaterThanOrEqual(result.bytes, 40_000, "its contents count as bytes")
  }

  func testUnreadableFoldersAreSkippedNotFatal() throws {
    let root = try tree()
    let closed = try sandbox.dir("closed", in: root)
    try sandbox.file("secret", bytes: 9_000, in: closed)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
    locked.append(closed)
    guard getuid() != 0 else { throw XCTSkip("root reads everything") }
    let result = FolderSizer.walkSync(root).total
    XCTAssertEqual(result.files, 4, "everything readable is counted")
    XCTAssertTrue(result.complete)
  }

  func testABudgetStopsTheWalkWithALowerBound() throws {
    let root = try sandbox.dir("many")
    for folder in 0..<20 {
      let dir = try sandbox.dir("d\(folder)", in: root)
      for file in 0..<50 { try sandbox.file("f\(file)", bytes: 10, in: dir) }
    }
    let full = FolderSizer.walkSync(root).total
    let budgeted = FolderSizer.walkSync(
      root, budget: FolderSizer.Budget(maxEntries: 300, maxDuration: .infinity)
    ).total
    XCTAssertFalse(budgeted.complete)
    XCTAssertLessThan(budgeted.files, full.files)
    XCTAssertGreaterThan(budgeted.files, 0, "a lower bound, not nothing")
    XCTAssertLessThanOrEqual(budgeted.bytes, full.bytes)
  }

  func testCancellationStopsTheWalk() async throws {
    let root = try sandbox.dir("cancel")
    for folder in 0..<3 {
      let dir = try sandbox.dir("d\(folder)", in: root)
      for file in 0..<10 { try sandbox.file("f\(file)", in: dir) }
    }
    let flag = FolderSizer.StopFlag()
    flag.stop()
    let stopped = FolderSizer.walkSync(root, stop: flag).total
    XCTAssertFalse(stopped.complete, "a stopped walk reports what it had, marked incomplete")

    // Cancelled from inside, before the walk starts: no race to win, so a
    // small tree is enough.
    let outcome = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await FolderSizer.size(of: root)
    }.value
    XCTAssertTrue(outcome.cancelled, "cancelling the caller reaches the walk")
    XCTAssertFalse(outcome.total.complete)
  }

  func testACancelledWalkKeepsTheSubfoldersItFinished() throws {
    let root = try sandbox.dir("partial")
    for folder in 0..<5 {
      let dir = try sandbox.dir("d\(folder)", in: root)
      for file in 0..<20 { try sandbox.file("f\(file)", in: dir) }
    }
    // The walk asks `reuse` before each subfolder: stop it as the third one begins.
    let flag = FolderSizer.StopFlag()
    let asked = CallCounter()
    let outcome = FolderSizer.walkSync(
      root,
      reuse: { _, _ in
        if asked.increment() == 3 { flag.stop() }
        return nil
      }, stop: flag)
    XCTAssertTrue(outcome.cancelled)
    XCTAssertFalse(outcome.total.complete)
    XCTAssertEqual(
      outcome.subtotals.count, 2, "the two subfolders finished before the stop are kept")
    XCTAssertTrue(outcome.subtotals.allSatisfy { $0.result.complete && $0.result.files == 20 })
  }

  func testKnownSubfolderTotalsAreReusedInsteadOfWalked() throws {
    let root = try sandbox.dir("reuse")
    let cached = try sandbox.dir("cached", in: root)
    try sandbox.file("small", bytes: 10, in: cached)
    try sandbox.file("loose", bytes: 10, in: root)
    let cachedPath = cached.path
    let pretend = FolderSizer.Totals(bytes: 9_000_000, files: 77, folders: 3)
    let outcome = FolderSizer.walkSync(
      root, reuse: { path, _ in path == cachedPath ? pretend : nil })
    XCTAssertEqual(outcome.total.files, 78, "77 from the known total, 1 loose file")
    XCTAssertEqual(outcome.total.folders, 4, "the known folder plus its 3")
    XCTAssertGreaterThanOrEqual(outcome.total.bytes, 9_000_000)
    XCTAssertFalse(
      outcome.subtotals.contains { $0.path == cachedPath }, "not walked, so not re-reported")

    let incomplete = FolderSizer.walkSync(
      root, reuse: { _, _ in FolderSizer.Totals(bytes: 1, files: 1, folders: 0, complete: false) })
    XCTAssertEqual(incomplete.total.files, 2, "a lower bound is never reused: the folder is walked")
  }

  func testMissingRootIsEmptyNotACrash() {
    let result = FolderSizer.walkSync(sandbox.root.appendingPathComponent("nope")).total
    XCTAssertEqual(result, FolderSizer.Totals(complete: false), "empty, and not a trusted size")
  }

  // MARK: Hardening (G5)

  /// The live number only grows: finished folders and the one being read
  /// both count, so Properties never jumps back.
  func testLiveProgressOnlyGrows() throws {
    let root = sandbox.root
    for folder in ["a", "a/b", "c"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
      for index in 0..<5 {
        try Data(repeating: 1, count: 5_000).write(
          to: root.appendingPathComponent("\(folder)/f\(index)"))
      }
    }
    var reported: [Int64] = []
    let outcome = FolderSizer.walkSync(root, progressInterval: 0) { reported.append($0.bytes) }
    XCTAssertFalse(reported.isEmpty)
    XCTAssertEqual(reported, reported.sorted(), "never down: \(reported)")
    XCTAssertEqual(reported.last, outcome.total.bytes)
  }

  /// A root that cannot be opened is not "0 bytes": the result is a lower
  /// bound, never cached as a trusted size.
  func testAnUnopenableRootIsIncomplete() throws {
    let locked = sandbox.root.appendingPathComponent("locked", isDirectory: true)
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    XCTAssertEqual(chmod(locked.path, 0o000), 0)
    defer { chmod(locked.path, 0o755) }
    guard (try? FileManager.default.contentsOfDirectory(atPath: locked.path)) == nil else {
      throw XCTSkip("running with rights that read any folder")
    }
    XCTAssertFalse(FolderSizer.walkSync(locked).total.complete)
  }
}

/// Counts calls from the walking thread.
private final class CallCounter: @unchecked Sendable {
  // `count` is only touched under `lock`.
  private let lock = NSLock()
  private var count = 0
  func increment() -> Int {
    lock.lock()
    defer { lock.unlock() }
    count += 1
    return count
  }
}
