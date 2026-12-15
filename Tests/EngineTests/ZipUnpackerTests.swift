import XCTest

/// Unpacking a whole zip whose contents will run: every doubtful entry
/// fails the unpack, and nothing escapes the folder or the limits.
final class ZipUnpackerTests: XCTestCase {
  var sandbox: Sandbox!
  var source: URL!
  var destination: URL!

  private let roomy = ZipUnpacker.Limits(maxFiles: 100, maxBytes: 10_000_000, maxDepth: 8)

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    source = try sandbox.dir("plugin")
    destination = try sandbox.dir("out")
    try Data("{}".utf8).write(to: source.appendingPathComponent("manifest.json"))
    let tool = source.appendingPathComponent("tool")
    try Data("#!/bin/sh\n".utf8).write(to: tool)
    // setuid on a file of one's own is allowed; it must not come out of the archive.
    try FileManager.default.setAttributes([.posixPermissions: 0o4755], ofItemAtPath: tool.path)
    try Data("x".utf8).write(to: try sandbox.dir("lib", in: source).appendingPathComponent("a.js"))
  }
  override func tearDown() { sandbox.tearDown() }

  private func zipSource(_ extra: [String] = []) throws -> URL {
    let zip = sandbox.root.appendingPathComponent("plugin-\(UUID().uuidString).zip")
    try runTool("/usr/bin/zip", ["-q", "-r"] + extra + [zip.path, "."], cwd: source)
    return zip
  }

  private func unpack(_ zip: URL, limits: ZipUnpacker.Limits? = nil) throws {
    try ZipUnpacker.unpack(zip, into: destination, limits: limits ?? roomy) { path in
      !path.hasPrefix("__MACOSX")
    }
  }

  private func mode(_ path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(
      atPath: destination.appendingPathComponent(path).path)
    return try XCTUnwrap(attributes[.posixPermissions] as? Int)
  }

  private func assertFails(
    _ zip: URL, with expected: ZipUnpacker.Failure, limits: ZipUnpacker.Limits? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try unpack(zip, limits: limits), file: file, line: line) { error in
      XCTAssertEqual(error as? ZipUnpacker.Failure, expected, file: file, line: line)
    }
    let left = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
    XCTAssertEqual(left, [], "a refused archive writes nothing", file: file, line: line)
  }

  func testUnpacksTheTreeKeepingOnlyTheExecuteBit() throws {
    try unpack(try zipSource())
    XCTAssertEqual(try mode("tool"), 0o755, "executable, without setuid")
    XCTAssertEqual(try mode("manifest.json"), 0o644)
    XCTAssertEqual(
      try String(contentsOf: destination.appendingPathComponent("lib/a.js"), encoding: .utf8), "x")
  }

  func testALinkFailsTheUnpack() throws {
    try FileManager.default.createSymbolicLink(
      atPath: source.appendingPathComponent("secrets").path, withDestinationPath: "/etc")
    assertFails(try zipSource(["-y"]), with: .link("secrets"))
  }

  func testAPasswordFailsTheUnpack() throws {
    let zip = try zipSource(["-P", "secret"])
    XCTAssertThrowsError(try unpack(zip)) { error in
      guard case .encrypted? = error as? ZipUnpacker.Failure else {
        return XCTFail("expected .encrypted, got \(error)")
      }
    }
  }

  func testNamesThatLeaveTheFolderFailTheUnpack() throws {
    for name in ["../evil.txt", "/Users/evil.txt", "a/../../evil.txt"] {
      let zip = try sandbox.craftZip("evil.zip", entries: [(name, Data("x".utf8), nil, nil)])
      assertFails(zip, with: .unsafeName(name))
    }
  }

  func testTwoNamesForOneFileOnAMacFailTheUnpack() throws {
    let zip = try sandbox.craftZip(
      "clash.zip",
      entries: [
        ("Straße.txt", Data("a".utf8), nil, nil), ("STRASSE.txt", Data("b".utf8), nil, nil),
      ])
    assertFails(zip, with: .sameName("Straße.txt", "STRASSE.txt"))
  }

  func testAFolderListedTwiceIsOneFolder() throws {
    let zip = try sandbox.craftZip(
      "dirs.zip",
      entries: [
        ("lib/", Data(), nil, nil), ("lib/", Data(), nil, nil), ("lib/a.js", Data(), nil, nil),
      ])
    try unpack(zip)
    XCTAssertTrue(sandbox.exists(destination.appendingPathComponent("lib/a.js")))
  }

  func testTheLimitsHoldOnFilesBytesAndDepth() throws {
    let zip = try zipSource()
    assertFails(
      zip, with: .tooManyFiles(limit: 2),
      limits: .init(maxFiles: 2, maxBytes: 1_000, maxDepth: 8))
    assertFails(
      zip, with: .tooLarge(limit: 5), limits: .init(maxFiles: 100, maxBytes: 5, maxDepth: 8))
    assertFails(
      zip, with: .tooDeep("lib/a.js"), limits: .init(maxFiles: 100, maxBytes: 1_000, maxDepth: 1))
  }

  /// The limit counts declared sizes, so a header that understates its
  /// entry must not get more bytes onto the disk than it declared.
  func testAHeaderThatUnderstatesItsSizeWritesNoMoreThanItDeclares() throws {
    let zip = try sandbox.craftZip(
      "liar.zip", entries: [("big.bin", Data(repeating: 7, count: 4_096), 16, nil)])
    XCTAssertThrowsError(try unpack(zip, limits: .init(maxFiles: 10, maxBytes: 16, maxDepth: 4)))
    let written =
      try? FileManager.default.attributesOfItem(
        atPath: destination.appendingPathComponent("big.bin").path)[.size] as? Int
    XCTAssertNil(written, "the partial file is removed")
  }

  func testLeftOutPathsAreSkippedNotRefused() throws {
    let zip = try sandbox.craftZip(
      "mac.zip",
      entries: [
        ("a.txt", Data("a".utf8), nil, nil), ("__MACOSX/._a.txt", Data("r".utf8), nil, nil),
      ])
    try unpack(zip)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["a.txt"])
  }

  func testTheArchivesQuarantineMarkGoesOntoEverythingUnpacked() throws {
    var zip = try zipSource()
    var values = URLResourceValues()
    values.quarantineProperties = ["LSQuarantineAgentName": "OcelotTests"]
    try zip.setResourceValues(values)
    try unpack(zip)
    for path in ["tool", "lib", "lib/a.js"] {
      let marked = try destination.appendingPathComponent(path)
        .resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
      XCTAssertNotNil(marked, "\(path) keeps the mark of a download")
    }
  }

  func testAnArchiveWithoutTheMarkLeavesFilesUnmarked() throws {
    try unpack(try zipSource())
    let marked = try destination.appendingPathComponent("tool")
      .resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
    XCTAssertNil(marked)
  }

  func testAFileThatIsNotAZipIsRefused() throws {
    let text = try sandbox.file("notes.txt", bytes: 64)
    assertFails(text, with: .notZip)
  }
}
