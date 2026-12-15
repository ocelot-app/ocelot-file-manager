import XCTest

/// Byte progress and Cancel inside a file, on files of a few megabytes:
/// `copyfile` writes 1 MB blocks, so an 8 MB file reports several times.
final class FileCopierTests: XCTestCase {
  var sandbox: Sandbox!
  /// The bytes, every block reported: what a copy to another volume does.
  let dataCopier = FileCopier(clones: false, reportInterval: .zero)
  let fileSize = 8 * 1_024 * 1_024

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testADataCopyReportsGrowingBytesAndCopiesThemAll() throws {
    let source = try sandbox.file("big.bin", bytes: fileSize)
    let target = sandbox.root.appendingPathComponent("copy.bin")
    let reports = Reports()
    try dataCopier.copy(source, to: target, size: Int64(fileSize)) { reports.add($0) }

    let seen = reports.values
    XCTAssertGreaterThan(seen.count, 1, "more than one block reported")
    XCTAssertEqual(seen, seen.sorted(), "bytes only grow")
    XCTAssertLessThanOrEqual(seen.last ?? 0, Int64(fileSize))
    XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: source))
  }

  func testReportsAreThrottled() throws {
    let source = try sandbox.file("big.bin", bytes: fileSize)
    let reports = Reports()
    let hourly = FileCopier(clones: false, reportInterval: .seconds(3_600))
    try hourly.copy(
      source, to: sandbox.root.appendingPathComponent("copy.bin"), size: Int64(fileSize)
    ) {
      reports.add($0)
    }
    XCTAssertEqual(reports.values, [], "no block came an interval after the start")
  }

  func testCancelInsideTheFileStopsAndLeavesNoPartialCopy() async throws {
    let source = try sandbox.file("big.bin", bytes: fileSize)
    let target = sandbox.root.appendingPathComponent("copy.bin")
    let copier = dataCopier
    let size = Int64(fileSize)
    let task = Task {
      try copier.copy(source, to: target, size: size) { _ in
        withUnsafeCurrentTask { $0?.cancel() }  // Cancel pressed after the first block
      }
    }
    do {
      try await task.value
      XCTFail("the copy ran to the end")
    } catch is CancellationError {
      XCTAssertFalse(FSIdentity.exists(target), "the partial copy is removed")
      let left = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
      XCTAssertEqual(left.filter(StagingLedger.isStagingName), [], "and so is its staging")
    }
  }

  /// A write that keeps failing (a full disk, an unplugged one) ends the
  /// copy with the error; it must not be retried forever. The file size
  /// limit makes every write past 1 MB fail with EFBIG, no disk needed.
  func testAWriteErrorEndsTheCopyInsteadOfRetrying() throws {
    let source = try sandbox.file("big.bin", bytes: fileSize)
    let target = sandbox.root.appendingPathComponent("copy.bin")
    var saved = rlimit()
    getrlimit(RLIMIT_FSIZE, &saved)
    let savedSignal = signal(SIGXFSZ, SIG_IGN)
    var capped = rlimit(rlim_cur: 1_024 * 1_024, rlim_max: saved.rlim_max)
    setrlimit(RLIMIT_FSIZE, &capped)
    defer {
      setrlimit(RLIMIT_FSIZE, &saved)
      signal(SIGXFSZ, savedSignal)
    }
    let ended = expectation(description: "the copy returned")
    let copier = dataCopier
    let outcome = Outcome()
    Thread.detachNewThread {
      do {
        try copier.copy(source, to: target, size: 8 * 1_024 * 1_024) { _ in }
      } catch {
        outcome.set((error as NSError).code)
      }
      ended.fulfill()
    }
    wait(for: [ended], timeout: 10)
    XCTAssertEqual(outcome.value, Int(EFBIG))
    XCTAssertFalse(FSIdentity.exists(target), "copyfile removed its partial file")
  }

  func testASparseFileKeepsItsHoles() throws {
    let source = sandbox.root.appendingPathComponent("disk.img")
    XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: nil))
    let handle = try FileHandle(forWritingTo: source)
    try handle.truncate(atOffset: 256 * 1_024 * 1_024)  // 256 MB of hole
    try handle.close()
    let target = sandbox.root.appendingPathComponent("copy.img")
    try dataCopier.copy(source, to: target, size: 256 * 1_024 * 1_024) { _ in }
    let used =
      try target.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
      .totalFileAllocatedSize ?? .max
    XCTAssertLessThan(used, 1_024 * 1_024, "the hole was not written out as zeros")
  }

  func testAnExistingTargetIsNeverWrittenOver() throws {
    let source = try sandbox.file("a.bin", bytes: 10)
    let target = try sandbox.file("b.bin", bytes: 3)
    XCTAssertThrowsError(try FileCopier().copy(source, to: target, size: 10) { _ in }) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
    }
    XCTAssertEqual(try Data(contentsOf: target).count, 3, "the existing file is untouched")
  }

  func testASymlinkIsCopiedAsALink() throws {
    let file = try sandbox.file("real.txt", bytes: 4)
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let target = sandbox.root.appendingPathComponent("link copy")
    try FileCopier().copy(link, to: target, size: 0) { _ in }
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: target.path), file.path)
  }

  func testAVanishedSourceSaysSo() throws {
    let missing = sandbox.root.appendingPathComponent("gone.bin")
    let target = sandbox.root.appendingPathComponent("copy.bin")
    XCTAssertThrowsError(try FileCopier().copy(missing, to: target, size: 0) { _ in }) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
    }
    XCTAssertFalse(FSIdentity.exists(target))
  }

  func testTheBarCountsTheShareOfTheFileBeingCopied() {
    var progress = OperationProgress(done: 1, total: 4, currentName: "big.bin")
    XCTAssertEqual(progress.fraction, 0.25)
    progress.fileBytes = 1_000
    progress.fileBytesDone = 500
    XCTAssertEqual(progress.fraction, 0.375, "one item and a half of four")
    progress.fileBytesDone = 5_000
    XCTAssertEqual(progress.fileFraction, 1, "never past the file's own size")
  }

  func testCancelInsideAFileEndsTheRunWithoutAFailure() async throws {
    let source = try sandbox.file("big.bin", bytes: fileSize)
    let dest = try sandbox.dir("dest")
    let plan = ConflictScanner().scan(kind: .copy, sources: [source], destination: dest)
    let engine = OperationEngine(copier: dataCopier)
    let reports = Reports()
    let task = Task {
      try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { update in
        guard update.fileBytesDone > 0 else { return }
        reports.add(update.fileBytesDone)
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    let record = try await task.value
    XCTAssertTrue(record.cancelled)
    XCTAssertTrue(record.failures.isEmpty, "Cancel is not a failure")
    XCTAssertTrue(record.created.isEmpty, "the half-copied file is not a created item")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [])
    XCTAssertFalse(reports.values.isEmpty, "the engine passed the bytes on")
  }
}

/// The error code a copying thread ended with.
private final class Outcome: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`: written by the copying thread, read after it ended.
  private var stored: Int?

  func set(_ value: Int) {
    lock.lock()
    defer { lock.unlock() }
    stored = value
  }

  var value: Int? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

/// Progress values gathered from the copying thread.
private final class Reports: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`: written from the copying thread, read by the test.
  private var stored: [Int64] = []

  func add(_ value: Int64) {
    lock.lock()
    defer { lock.unlock() }
    stored.append(value)
  }

  var values: [Int64] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
