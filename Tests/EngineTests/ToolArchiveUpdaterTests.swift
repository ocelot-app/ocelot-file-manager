import XCTest

/// 7z and cpio: written again in full by the system's `tar`.
final class ToolArchiveUpdaterTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Names that mean something to the tool's patterns and substitutions,
  /// and names that only start like the one replaced.
  private var files: [String: Data] {
    [
      "a.txt": .text("first file\n"),
      "a.txt2": .text("starts like a.txt"),
      "sub/a.txt": .text("the same name in a folder"),
      "sub/b.bin": .random(40_000, seed: 5),
      "empty/": Data(),
      "файл ñ.txt": .text("unicode name"),
      "star*[1]?.txt": .text("pattern characters"),
      "til~de & pipe|x.txt": .text("substitution characters"),
      "with space.txt": .text("a space"),
    ]
  }

  private func archive(_ name: String, format: String, tree: URL? = nil) throws -> URL {
    try sandbox.tarArchive(
      name, of: try tree ?? sandbox.tree(files, named: "src-\(name)"),
      options: ["--format=\(format)"])
  }

  private func assertEveryNameUpdates(_ archive: URL, line: UInt = #line) throws {
    for path in files.keys.sorted() where !path.hasSuffix("/") {
      try sandbox.assertUpdates(archive, path, with: .random(3_000, seed: 8), line: line)
    }
    // Twice the same entry, the second time to nothing.
    try sandbox.assertUpdates(archive, "a.txt", with: Data(), line: line)
    try sandbox.assertUpdates(archive, "sub/b.bin", with: .random(90_000, seed: 9), line: line)
  }

  func testSevenZip() throws {
    let archive = try archive("packed.7z", format: "7zip")
    try assertEveryNameUpdates(archive)
    XCTAssertEqual(try ToolArchiveUpdater.kind(of: archive), .sevenZip)
  }

  func testCpio() throws {
    let portable = try archive("portable.cpio", format: "odc")
    try assertEveryNameUpdates(portable)
    XCTAssertEqual(try ToolArchiveUpdater.kind(of: portable), .cpioPortable)
    let new = try archive("new.cpio", format: "newc")
    try assertEveryNameUpdates(new)
    XCTAssertEqual(try ToolArchiveUpdater.kind(of: new), .cpioNew)
  }

  /// The tool's list holds a date as seconds and a whole number of
  /// nanoseconds: a fraction that begins with a zero must not lose it, in
  /// the archive or in the mark that the next update is compared with.
  func testADateWithASmallFractionOfASecond() throws {
    XCTAssertEqual(
      ToolArchiveUpdater.listedTime(Date(timeIntervalSince1970: 1_700_000_000.0625)),
      "1700000000.062500000")
    XCTAssertEqual(
      ToolArchiveUpdater.listedTime(Date(timeIntervalSince1970: 1_700_000_000.5)),
      "1700000000.500000000")
    XCTAssertEqual(ToolArchiveUpdater.listedTime(Date(timeIntervalSince1970: 7)), "7.000000000")
    // 1/16 s is exact in binary, so the file system and the archive hold the same value.
    let saved = Date(timeIntervalSince1970: 1_700_000_000.0625)
    let archive = try archive("fraction.7z", format: "7zip")
    let mark = try sandbox.assertUpdates(archive, "a.txt", with: .text("saved"), saved: saved)
    let out = sandbox.root.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try runTool("/usr/bin/tar", ["-xf", archive.path, "-C", out.path, "./a.txt"])
    let extracted = try XCTUnwrap(
      try FileManager.default.attributesOfItem(atPath: out.appendingPathComponent("a.txt").path)[
        .modificationDate] as? Date)
    XCTAssertEqual(extracted.timeIntervalSince1970, 1_700_000_000.0625, accuracy: 0.000_001)
    // The next save is compared with that mark and goes in.
    let again = try sandbox.changedFile(.text("saved again"))
    _ = try ArchiveUpdater().update(
      .init(archive: archive, entryPath: "a.txt", expected: mark, file: again))
  }

  /// The replaced entry keeps its mode; the others keep theirs.
  func testAnExecutableStaysExecutable() throws {
    let tree = try sandbox.tree(["run.sh": .text("#!/bin/sh\n"), "plain.txt": .text("x")])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: tree.appendingPathComponent("run.sh").path)
    for format in ["7zip", "odc", "newc"] {
      let archive = try archive("modes-\(format)", format: format, tree: tree)
      try sandbox.assertUpdates(archive, "run.sh", with: .text("#!/bin/sh\necho new\n"))
      XCTAssertEqual(try mode(of: "run.sh", in: archive), "755", format)
      XCTAssertEqual(try mode(of: "plain.txt", in: archive), "644", format)
    }
  }

  private func mode(of name: String, in archive: URL) throws -> String? {
    let listing = try ToolArchiveUpdater.listing(of: archive)
    let line = try XCTUnwrap((listing[name] ?? listing["./" + name])?.first)
    return ToolArchiveUpdater.facts(line)["mode"]
  }

  func testAHardLinkedEntryIsRefused() throws {
    let tree = try sandbox.tree(["one.bin": .random(2_000, seed: 1), "other.txt": .text("x")])
    try FileManager.default.linkItem(
      at: tree.appendingPathComponent("one.bin"), to: tree.appendingPathComponent("two.bin"))
    let archive = try archive("links.cpio", format: "newc", tree: tree)
    let listed = try ArchiveProbe.index(of: archive)
    for name in ["one.bin", "two.bin"] where listed.entry(at: name)?.isExtractable == true {
      try sandbox.assertRefuses(archive, name, .hardLink)
    }
    try sandbox.assertUpdates(archive, "other.txt", with: .text("the file beside the links"))
  }

  func testFormatsWithoutAWriterAreRefused() throws {
    let tree = try sandbox.tree(["a.txt": .text("x")])
    let image = try archive("disc.iso", format: "iso9660", tree: tree)
    try sandbox.assertRefuses(image, "a.txt", .formatNotWritable("ISO"))
    // The tool reads some names of a xar wrongly, so its listings prove nothing there.
    let table = try archive("table.xar", format: "xar", tree: tree)
    try sandbox.assertRefuses(table, "a.txt", .formatNotWritable("XAR"))

    func refusal(of head: [UInt8], named name: String) throws -> ArchiveUpdateError? {
      let file = sandbox.root.appendingPathComponent(name)
      try (Data(head) + Data(count: 64)).write(to: file)
      var refusal: ArchiveUpdateError?
      XCTAssertThrowsError(try ToolArchiveUpdater.kind(of: file)) {
        refusal = $0 as? ArchiveUpdateError
      }
      return refusal
    }
    XCTAssertEqual(
      try refusal(of: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00], named: "old.rar"),
      .formatNotWritable("RAR"))
    XCTAssertEqual(
      try refusal(of: Array("070702".utf8), named: "crc.cpio"),
      .unsupported("cpio with checksums"))
    XCTAssertEqual(
      try refusal(of: [0xC7, 0x71], named: "binary.cpio"), .unsupported("binary cpio"))
  }

  /// A rar file is refused by its first bytes, before anything reads it.
  func testARarIsRefusedBeforeItIsRead() throws {
    let archive = sandbox.root.appendingPathComponent("photos.rar")
    try (Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]) + Data(count: 64)).write(
      to: archive)
    try sandbox.assertRefuses(
      archive, "a.txt", .formatNotWritable("RAR"),
      mark: ArchiveEntryMark(size: 1, modified: nil, crc32: nil))
  }

  func testSubstitutionEscapesWhatTheToolReads() throws {
    XCTAssertEqual(
      try ToolArchiveUpdater.substitution(from: "temp", to: "./a~b\\c|d.txt"),
      "#^temp$#./a\\~b\\\\c|d.txt#")
    XCTAssertThrowsError(
      try ToolArchiveUpdater.substitution(from: "temp", to: "|#,;@%!\u{1}"))
    XCTAssertEqual(ToolArchiveUpdater.escapedForMtree("/tmp/a b\\ñ"), "/tmp/a\\040b\\134\\303\\261")
  }

  func testACheckFindsAnEntryThatChanged() throws {
    let archive = try archive("checked.7z", format: "7zip")
    var listing = try ToolArchiveUpdater.listing(of: archive)
    let name = try XCTUnwrap(listing.keys.first { $0.hasSuffix("sub/b.bin") })
    let target = try XCTUnwrap(listing.keys.first { $0.hasSuffix("a.txt2") })
    let changed = try sandbox.changedFile(.text("starts like a.txt"))
    // The same archive passes against its own listing…
    try ToolArchiveUpdater.check(archive, against: listing, replacing: target, file: changed)
    // …and fails once another entry's digest is not what it was.
    listing[name] = listing[name]?.map {
      $0.replacingOccurrences(of: "sha256digest=", with: "sha256digest=0")
    }
    XCTAssertThrowsError(
      try ToolArchiveUpdater.check(archive, against: listing, replacing: target, file: changed)
    ) { error in
      XCTAssertEqual(error as? ArchiveUpdateError, .checkFailed("an entry differs"))
    }
  }
}
