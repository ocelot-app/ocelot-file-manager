import XCTest

/// Load tests: speed at volume. Not part of `make test` (they compete for the
/// disk with everything running in parallel); `make test-highload` runs them.
final class EngineLoadTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testOutermostIsLinear() {
    let many = (0..<30_000).map { URL(fileURLWithPath: "/sandbox/folder/item\($0)") }
    let started = Date()
    XCTAssertEqual(FSIdentity.outermost(many).count, 30_000)
    XCTAssertLessThan(Date().timeIntervalSince(started), 2, "not 30 000² comparisons")
  }

  /// A rule over a big selection asks once per distinct type, not per item.
  func testAvailabilityChecksEachDistinctTypeOnce() {
    let rule = AvailabilityRule(utTypes: ["public.image"])
    let texts = (0..<30_000).map { makeItem("t\($0).txt", type: "public.plain-text") }
    let started = Date()
    XCTAssertFalse(rule.allows(selection: texts, directoryWritable: true))
    XCTAssertLessThan(Date().timeIntervalSince(started), 1)
  }

  func testThousandEntryZipListsFast() throws {
    let many = try sandbox.dir("many")
    for index in 0..<1_000 { try sandbox.file("f\(index).txt", bytes: 1, in: many) }
    let zip = sandbox.root.appendingPathComponent("many.zip")
    try ditto(many, to: zip)
    let cache = ArchiveIndexCache(capacity: 2)
    let started = Date()
    let opened = try cache.open(zip)
    let cold = Date().timeIntervalSince(started)
    XCTAssertEqual(opened.index.list("")?.count, 1_000)
    XCTAssertLessThan(cold, 0.5, "cold listing of 1 000 entries: \(cold) s")
    let again = Date()
    _ = try cache.open(zip)
    XCTAssertLessThan(Date().timeIntervalSince(again), 0.1, "cached listing")
  }

  /// Extracting a whole archive again finds every file as extracted with one
  /// `lstat` each: Extract Here and Open on a big archive must not re-check slowly.
  func testReusingTenThousandExtractedFilesIsFast() throws {
    let many = try sandbox.dir("many")
    for index in 0..<10_000 { try sandbox.file("f\(index).txt", bytes: 1, in: many) }
    let zip = sandbox.root.appendingPathComponent("many.zip")
    try ditto(many, to: zip)
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let materializer = ArchiveMaterializer(root: sandbox.root.appendingPathComponent("out"))
    let root = try XCTUnwrap(opened.index.list(""))
    _ = try materializer.materialize(root, from: opened, password: nil)
    let started = Date()
    _ = try materializer.materialize(root, from: opened, password: nil)
    let again = Date().timeIntervalSince(started)
    XCTAssertLessThan(again, 0.5, "10 000 files found as extracted: \(again) s")
  }

  private func ditto(_ folder: URL, to zip: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-c", "-k", "--norsrc", folder.path, zip.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "ditto")
  }
}
