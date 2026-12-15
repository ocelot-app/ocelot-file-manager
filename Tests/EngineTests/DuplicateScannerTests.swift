import XCTest

/// Staged duplicate detection, safe walks, and the keep rules.
final class DuplicateScannerTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() {
    if let walker = FileManager.default.enumerator(
      at: sandbox.root, includingPropertiesForKeys: nil)
    {
      for case let url as URL in walker { chmod(url.path, 0o755) }
    }
    sandbox.tearDown()
  }

  @discardableResult
  private func write(_ data: Data, _ name: String, in dir: URL? = nil, modified: Date? = nil) throws
    -> URL
  {
    let url = (dir ?? sandbox.root).appendingPathComponent(name)
    try data.write(to: url)
    if let modified {
      try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
    return url
  }

  private func scan(_ roots: [URL]? = nil, options: DuplicateScanner.Options = .init()) async throws
    -> DuplicateScanResult
  {
    try await DuplicateScanner.scan(roots: roots ?? [sandbox.root], options: options)
  }

  private func names(_ result: DuplicateScanResult) -> [[String]] {
    result.groups.map { $0.files.map(\.url.lastPathComponent).sorted() }
  }

  func testIdenticalContentIsOneGroupSameSizeOtherContentIsNot() async throws {
    let a = try sandbox.dir("a")
    let b = try sandbox.dir("b")
    try write(Data("same content".utf8), "one.txt", in: a)
    try write(Data("same content".utf8), "two.txt", in: b)
    try write(Data("SAME CONTENT".utf8), "other.txt", in: b)  // same size, different bytes
    try write(Data(), "empty1", in: a)
    try write(Data(), "empty2", in: b)  // empty files are not duplicates
    let result = try await scan()
    XCTAssertEqual(names(result), [["one.txt", "two.txt"]])
    XCTAssertEqual(result.groups.first?.size, 12)
    XCTAssertEqual(result.groups.first?.wastedBytes, 12)
    XCTAssertEqual(result.filesSeen, 7, "two folders and five files")
  }

  func testTheSameStartWithADifferentTailIsNotADuplicate() async throws {
    let start = Data(repeating: 0x41, count: DuplicateScanner.prefixBytes)
    try write(start + Data("tail-1".utf8), "x1.bin")
    try write(start + Data("tail-2".utf8), "x2.bin")
    try write(start + Data("tail-1".utf8), "x3.bin")
    let result = try await scan()
    XCTAssertEqual(
      names(result), [["x1.bin", "x3.bin"]],
      "the full hash separates what the 64 KB prefix could not")
  }

  func testHardLinksSymlinksAndPackagesAreNotCountedTwice() async throws {
    let original = try write(Data("linked".utf8), "original.txt")
    try FileManager.default.linkItem(
      at: original, to: sandbox.root.appendingPathComponent("hardlink.txt"))
    let folder = try sandbox.dir("folder")
    try write(Data("inside".utf8), "inside.txt", in: folder)
    try FileManager.default.createSymbolicLink(
      at: sandbox.root.appendingPathComponent("folder-link"), withDestinationURL: folder)
    let package = try sandbox.dir("App.app")
    try write(Data("inside".utf8), "copy.txt", in: try sandbox.dir("Contents", in: package))
    let result = try await scan()
    XCTAssertTrue(
      result.groups.isEmpty,
      "a hard link is the same file; links and packages are not descended: \(names(result))")
  }

  func testOverlappingRootsCountEachFileOnce() async throws {
    let sub = try sandbox.dir("sub")
    try write(Data("x".utf8), "only.txt", in: sub)
    let result = try await scan([sandbox.root, sub])
    XCTAssertTrue(
      result.groups.isEmpty, "the same file reached from two roots is not its own duplicate")
  }

  /// A folder and a link to it, chosen together: one file under two paths
  /// must not become a group whose "extra copy" is the only one.
  func testARootThatLinksToAnotherRootCountsEachFileOnce() async throws {
    let folder = try sandbox.dir("photos")
    try write(Data("only one".utf8), "only.jpg", in: folder)
    let link = sandbox.root.appendingPathComponent("photos-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let result = try await scan([folder, link])
    XCTAssertTrue(result.groups.isEmpty, "\(names(result))")
  }

  func testHardLinksInTwoRootsAreOneFile() async throws {
    let a = try sandbox.dir("a")
    let b = try sandbox.dir("b")
    let original = try write(Data("linked".utf8), "one.txt", in: a)
    try FileManager.default.linkItem(at: original, to: b.appendingPathComponent("two.txt"))
    let result = try await scan([a, b])
    XCTAssertTrue(result.groups.isEmpty, "\(names(result))")
  }

  func testHiddenFilesOnlyWhenAsked() async throws {
    try write(Data("dot".utf8), ".hidden-a")
    try write(Data("dot".utf8), "visible-a")
    let hidden = try await scan()
    XCTAssertTrue(hidden.groups.isEmpty)
    let shown = try await scan(options: .init(includeHidden: true))
    XCTAssertEqual(names(shown), [[".hidden-a", "visible-a"]])
  }

  func testUnreadableFilesAreSkippedAndCounted() async throws {
    try write(Data("secret".utf8), "a.txt")
    let locked = try write(Data("secret".utf8), "b.txt")
    try write(Data("secret".utf8), "c.txt")
    XCTAssertEqual(chmod(locked.path, 0o000), 0)
    guard (try? Data(contentsOf: locked)) == nil else {
      throw XCTSkip("running with rights that read any file")
    }
    let result = try await scan()
    XCTAssertEqual(names(result), [["a.txt", "c.txt"]])
    XCTAssertEqual(result.skipped, 1)
  }

  func testAFileChangedAfterTheListingIsNotReported() async throws {
    let url = try write(
      Data("before".utf8), "f.txt", modified: Date(timeIntervalSince1970: 1_000_000))
    var tally = DuplicateScanner.Tally()
    let listed = try await DuplicateScanner.list(
      roots: [sandbox.root], options: .init(), isNetwork: { _ in false }, tally: &tally,
      reporter: ProgressThrottle { _ in })
    let candidate = try XCTUnwrap(listed.first { $0.url.lastPathComponent == "f.txt" })
    XCTAssertTrue(DuplicateScanner.stillAsListed(candidate))
    try write(Data("after!".utf8), "f.txt")
    XCTAssertFalse(DuplicateScanner.stillAsListed(candidate), "same size, new date: changed")
    try FileManager.default.removeItem(at: url)
    XCTAssertFalse(DuplicateScanner.stillAsListed(candidate), "vanished")
  }

  func testHashingRefusesFifosAndLinksWithoutBlocking() throws {
    let fifo = sandbox.root.appendingPathComponent("pipe")
    guard mkfifo(fifo.path, 0o600) == 0 else { throw XCTSkip("cannot create a FIFO here") }
    XCTAssertThrowsError(
      try DuplicateScanner.sha256(of: fifo, bytes: 10), "a FIFO is refused, not waited on")
    let target = try write(Data("t".utf8), "target")
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    XCTAssertThrowsError(
      try DuplicateScanner.sha256(of: link, bytes: 1), "a link is never followed")
    XCTAssertEqual(try DuplicateScanner.sha256(of: target, bytes: 1).count, 64)
  }

  func testCancellationStopsAScan() async throws {
    let big = Data(repeating: 7, count: 4 * 1_024 * 1_024)
    for index in 0..<20 { try write(big, "big\(index).bin") }
    let task = Task { try await DuplicateScanner.scan(roots: [self.sandbox.root]) }
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("a cancelled scan throws")
    } catch is CancellationError {
    }
  }

  func testKeepRulesNeverRemoveTheWholeGroup() {
    let old = DuplicateFile(
      url: URL(fileURLWithPath: "/a/very/deep/old.txt"), modified: Date(timeIntervalSince1970: 1))
    let new = DuplicateFile(
      url: URL(fileURLWithPath: "/b/new.txt"), modified: Date(timeIntervalSince1970: 3))
    let mid = DuplicateFile(url: URL(fileURLWithPath: "/c/mid/mid.txt"), modified: nil)
    let group = DuplicateGroup(id: "h", size: 10, files: [old, new, mid])
    XCTAssertEqual(group.kept(by: .newest), new)
    XCTAssertEqual(group.kept(by: .oldest), old, "a copy without a date is not the oldest")
    XCTAssertEqual(group.kept(by: .shortestPath), new)
    for rule in DuplicateGroup.KeepRule.allCases {
      XCTAssertEqual(group.removals(by: rule).count, 2, "\(rule): all but one")
    }
    XCTAssertEqual(group.wastedBytes, 20)
    XCTAssertEqual(
      DuplicateGroup(id: "e", size: 1, files: []).removals(by: .newest), [],
      "an empty group removes nothing")
  }

  /// A network root is listed on GCD under a deadline; the result is the same.
  func testANetworkRootIsListedLikeALocalOne() async throws {
    try write(Data("same".utf8), "a.txt")
    try write(Data("same".utf8), "b.txt")
    let local = try await DuplicateScanner.scan(roots: [sandbox.root])
    let network = try await DuplicateScanner.scan(roots: [sandbox.root], isNetwork: { _ in true })
    XCTAssertEqual(names(network), names(local))
    XCTAssertEqual(network.filesSeen, local.filesSeen)
  }
}
