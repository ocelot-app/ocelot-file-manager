import XCTest

final class TarUpdaterTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private static let longName = String(repeating: "long-folder-name/", count: 9) + "deep file.txt"

  private var files: [String: Data] {
    [
      "a.txt": .text("first file\n"),
      "sub/b.txt": .text(String(repeating: "compressible ", count: 400)),
      "sub/c.bin": .random(5_000, seed: 3),
      "empty/": Data(),
      "файл ñ.txt": .text("unicode name"),
      Self.longName: .text("a name past the header's hundred bytes"),
      "z-last.txt": .text("the last entry\n"),
    ]
  }

  /// The tree with a symbolic link, a hard link and an executable in it.
  private func tree() throws -> URL {
    let tree = try sandbox.tree(files)
    let fm = FileManager.default
    try fm.createSymbolicLink(
      atPath: tree.appendingPathComponent("link").path, withDestinationPath: "a.txt")
    try fm.linkItem(
      at: tree.appendingPathComponent("sub/c.bin"), to: tree.appendingPathComponent("hard.bin"))
    try sandbox.tree(["run.sh": .text("#!/bin/sh\n")], named: "src")
    try fm.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: tree.appendingPathComponent("run.sh").path)
    return tree
  }

  /// `tar -tv` of every entry but `path`: kind, mode, owner, size, date, name, link target.
  private func systemListing(of archive: URL, without path: String) throws -> [String] {
    // The tool prints the bytes of a name outside ASCII as octal escapes.
    let printed = Self.asTheToolPrints(path)
    return try runTool("/usr/bin/tar", ["-tvf", archive.path]).split(separator: "\n")
      .map(String.init)
      .filter { !$0.hasSuffix(" ./" + printed) && !$0.hasSuffix(" " + printed) }
  }

  private static func asTheToolPrints(_ path: String) -> String {
    // The file system keeps names decomposed, and so does the archive.
    let bytes = Array(path.decomposedStringWithCanonicalMapping.utf8)
    guard bytes.contains(where: { $0 >= 0x80 }) else { return path }
    return bytes.map { byte in
      byte < 0x80
        ? String(UnicodeScalar(byte)) : "\\" + String(byte, radix: 8)
    }.joined()
  }

  private func assertUpdates(
    _ archive: URL, _ path: String, with content: Data, line: UInt = #line
  ) throws {
    let before = try systemListing(of: archive, without: path)
    try sandbox.assertUpdates(archive, path, with: content, line: line)
    XCTAssertEqual(try systemListing(of: archive, without: path), before, line: line)
    // The system's reader finds the new bytes too.
    let extracted = sandbox.root.appendingPathComponent("system-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: extracted) }
    try runTool("/usr/bin/tar", ["-xf", archive.path, "-C", extracted.path, "./" + path])
    XCTAssertEqual(
      try Data(contentsOf: extracted.appendingPathComponent(path)), content, line: line)
  }

  func testLinksOwnersAndPaxHeadersStay() throws {
    for format in ["ustar", "pax", "gnutar"] {
      let archive = try sandbox.tarArchive(
        "\(format).tar", of: try tree(), options: ["--format=\(format)"])
      for path in ["a.txt", "sub/b.txt", "z-last.txt", "файл ñ.txt", "run.sh"] {
        try assertUpdates(archive, path, with: .random(3_000, seed: 9))
        try assertUpdates(archive, path, with: Data())
        try assertUpdates(archive, path, with: .text(String(repeating: "longer ", count: 900)))
      }
      XCTAssertTrue(try ArchiveProbe.entry("run.sh", in: archive).isExecutable)
      try FileManager.default.removeItem(at: sandbox.root.appendingPathComponent("src"))
    }
  }

  func testALongNameEntryIsUpdated() throws {
    for format in ["pax", "gnutar"] {
      let archive = try sandbox.tarArchive(
        "long-\(format).tar", of: try sandbox.tree(files, named: "long-\(format)"),
        options: ["--format=\(format)"])
      try assertUpdates(archive, Self.longName, with: .text("new content under a long name"))
    }
  }

  func testCompressedTars() throws {
    let tree = try tree()
    let forms: [(String, String)] = [("tar.gz", "-z"), ("tar.xz", "-J"), ("tar.bz2", "-j")]
    for (suffix, option) in forms {
      let archive = try sandbox.tarArchive("packed.\(suffix)", of: tree, options: [option])
      try assertUpdates(archive, "sub/b.txt", with: .random(20_000, seed: 4))
      try assertUpdates(archive, "a.txt", with: .text("second update"))
      let format = try ArchiveFormat.detect(fileURL: archive)
      XCTAssertEqual(format, ArchiveFormat.byExtension(archive.lastPathComponent))
    }
  }

  /// tar.bz2 is listed for the reader by the system tool, which prints the
  /// fraction of a second in its own form. The mark an update returns is
  /// the one the reader gives, or the next save would be refused.
  func testACompressedTarsMarkIsTheReaders() throws {
    let saved = Date(timeIntervalSince1970: 1_700_000_000.0625)
    let tree = try tree()
    for (suffix, option) in [("tar.bz2", "-j"), ("tar.gz", "-z")] {
      let archive = try sandbox.tarArchive("fraction.\(suffix)", of: tree, options: [option])
      let mark = try sandbox.assertUpdates(archive, "a.txt", with: .text("saved"), saved: saved)
      let again = try sandbox.changedFile(.text("saved again"), named: "again-\(suffix)")
      _ = try ArchiveUpdater().update(
        .init(archive: archive, entryPath: "a.txt", expected: mark, file: again))
    }
  }

  /// A hard link's other name shows the new content, as on a disk.
  func testAHardLinkFollowsItsFile() throws {
    let archive = try sandbox.tarArchive("links.tar", of: try tree(), options: ["--format=pax"])
    // Whichever of the two names holds the data is the file; the other is the link.
    let holder =
      try ArchiveProbe.entry("sub/c.bin", in: archive).isExtractable ? "sub/c.bin" : "hard.bin"
    let other = holder == "sub/c.bin" ? "hard.bin" : "sub/c.bin"
    guard try ArchiveProbe.entry(holder, in: archive).isExtractable else {
      throw XCTSkip("the archiver wrote no hard link")
    }
    let content = Data.text("content of both names")
    try sandbox.assertUpdates(archive, holder, with: content)
    let extracted = try sandbox.dir("out")
    try runTool("/usr/bin/tar", ["-xf", archive.path, "-C", extracted.path])
    XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent(other)), content)
  }

  func testTheEndOfTheArchive() throws {
    let tree = try sandbox.tree(files)
    // Padded to whole records of 10 240 bytes, as archivers write.
    let padded = try sandbox.tarArchive(
      "padded.tar", of: tree, options: ["--format=ustar", "-b", "20"])
    XCTAssertEqual(try Data(contentsOf: padded).count % 10_240, 0)
    try sandbox.assertUpdates(padded, "a.txt", with: .random(30_000, seed: 2))
    XCTAssertEqual(try Data(contentsOf: padded).count % 10_240, 0)
    // One block per record: the end mark alone follows the entries.
    let tight = try sandbox.tarArchive(
      "tight.tar", of: tree, options: ["--format=ustar", "-b", "1"])
    let sizeBefore = try Data(contentsOf: tight).count
    try sandbox.assertUpdates(
      tight, "a.txt", with: Data.text("first file\n") + Data.random(1_024, seed: 2))
    XCTAssertEqual(try Data(contentsOf: tight).count, sizeBefore + 1_024)
    // No end mark at all, and something that is not zeros after the mark.
    let entries = try Data(contentsOf: tight).dropLast(1_024)
    let bare = sandbox.root.appendingPathComponent("bare.tar")
    try Data(entries).write(to: bare)
    try sandbox.assertUpdates(bare, "a.txt", with: .text("x"))
    XCTAssertEqual(try Data(contentsOf: bare).suffix(512).contains { $0 != 0 }, true)
    let trailer = sandbox.root.appendingPathComponent("trailer.tar")
    try (Data(entries) + Data(count: 1_024) + Data("trailer".utf8)).write(to: trailer)
    try sandbox.assertUpdates(trailer, "a.txt", with: .text("x"))
    XCTAssertEqual(
      try Data(contentsOf: trailer).suffix(1_031), Data(count: 1_024) + Data("trailer".utf8))
  }

  func testADuplicateNameIsRefused() throws {
    let tree = try sandbox.tree(files)
    let archive = try sandbox.tarArchive("twice.tar", of: tree, options: ["--format=ustar"])
    try runTool("/usr/bin/tar", ["-rf", archive.path, "./a.txt"], cwd: tree)
    try sandbox.assertRefuses(archive, "a.txt", .duplicateName)
  }

  func testASparseEntryIsRefused() throws {
    // An extended header that marks the next entry as sparse, written by hand.
    var header = [UInt8](repeating: 0, count: 512)
    func put(_ text: String, at offset: Int) {
      header.replaceSubrange(offset..<(offset + text.utf8.count), with: Array(text.utf8))
    }
    put("0000644", at: 100)
    put("ustar", at: 257)
    put("00", at: 263)
    var pax = header
    pax[156] = UInt8(ascii: "x")
    let records = TarPax.record("GNU.sparse.major", "1")
    var file = header
    file.replaceSubrange(0..<8, with: Array("holes.db".utf8))
    file[156] = UInt8(ascii: "0")
    var stream = TarHeaderPatch.apply(to: Data(pax), size: Int64(records.count), time: 0)
    stream += records + Data(count: 512 - records.count)
    stream += TarHeaderPatch.apply(to: Data(file), size: 5, time: 0)
    stream += Data("12345".utf8) + Data(count: 507) + Data(count: 1_024)
    let archive = sandbox.root.appendingPathComponent("sparse.tar")
    try stream.write(to: archive)
    try sandbox.assertRefuses(archive, "holes.db", .unsupported("not a plain file entry"))
  }

  func testAnExtendedHeaderKeepsItsOtherRecords() throws {
    let old =
      TarPax.record("path", "ñ.txt") + TarPax.record("size", "5") + TarPax.record("mtime", "1.5")
      + TarPax.record("SCHILY.xattr.user.note", "kept")
    let new = try TarPax.updated(
      old, size: 9, modified: Date(timeIntervalSince1970: 1_700_000_000.25))
    XCTAssertEqual(
      TarReader.parsePax(new),
      ["path": "ñ.txt", "mtime": "1700000000.25", "SCHILY.xattr.user.note": "kept"])
    // A size the header's field cannot hold is said here.
    let huge = try TarPax.updated(
      old, size: TarUpdater.maxOctal + 1, modified: Date(timeIntervalSince1970: 2))
    XCTAssertEqual(TarReader.parsePax(huge)["size"], "8589934592")
    XCTAssertEqual(TarReader.parsePax(huge)["mtime"], "2")
  }

  /// The second stream's entries must not go: to a decoder that stops at
  /// the first end, such an archive looks whole.
  func testAnArchiveOfSeveralCompressedStreams() throws {
    let plain = try sandbox.tarArchive(
      "plain.tar", of: try sandbox.tree(files), options: ["--format=pax"])
    let bytes = try Data(contentsOf: plain)
    let archive = sandbox.root.appendingPathComponent("joined.tar.gz")
    var joined = Data()
    for (number, part) in [bytes.prefix(3_000), bytes.dropFirst(3_000)].enumerated() {
      let file = sandbox.root.appendingPathComponent("part-\(number)")
      try part.write(to: file)
      try runTool("/usr/bin/gzip", [file.path])
      joined += try Data(contentsOf: file.appendingPathExtension("gz"))
    }
    try joined.write(to: archive)
    XCTAssertNotNil(try ArchiveProbe.index(of: archive).entry(at: "z-last.txt"))
    try sandbox.assertUpdates(archive, "a.txt", with: .text("changed"))
  }

  /// A damaged stream is not written again as if it were whole.
  func testADamagedCompressedStreamIsRefused() throws {
    let tree = try sandbox.tree(files)
    for (suffix, option) in [("tar.gz", "-z"), ("tar.xz", "-J"), ("tar.bz2", "-j")] {
      let archive = try sandbox.tarArchive("more.\(suffix)", of: tree, options: [option])
      let handle = try FileHandle(forWritingTo: archive)
      try handle.seekToEnd()
      try handle.write(contentsOf: Data("not a part of it".utf8))
      try handle.close()
      let before = try Data(contentsOf: archive)
      let mark = ArchiveEntryMark(try ArchiveProbe.entry("a.txt", in: archive))
      let changed = try sandbox.changedFile(.text("x"))
      XCTAssertThrowsError(
        try ArchiveUpdater().update(
          .init(archive: archive, entryPath: "a.txt", expected: mark, file: changed)), suffix)
      XCTAssertEqual(try Data(contentsOf: archive), before, suffix)
      XCTAssertEqual(sandbox.leftovers(beside: archive), [], suffix)
    }
  }

  /// A header that stands last, with no entry after it, is carried over.
  func testHeadersBeforeTheEndMarkStay() throws {
    let tight = try sandbox.tarArchive(
      "tight.tar", of: try sandbox.tree(files), options: ["--format=ustar", "-b", "1"])
    var header = [UInt8](repeating: 0, count: 512)
    header.replaceSubrange(0..<6, with: Array("global".utf8))
    header.replaceSubrange(257..<262, with: Array("ustar".utf8))
    header[156] = UInt8(ascii: "g")
    let records = TarPax.record("comment", "the last header")
    let last =
      TarHeaderPatch.apply(to: Data(header), size: Int64(records.count), time: 0) + records
      + Data(count: 512 - records.count)
    let archive = sandbox.root.appendingPathComponent("global.tar")
    try (Data(try Data(contentsOf: tight).dropLast(1_024)) + last + Data(count: 1_024)).write(
      to: archive)
    try sandbox.assertUpdates(archive, "a.txt", with: .random(3_000, seed: 4))
    XCTAssertNotNil(try Data(contentsOf: archive).range(of: Data("the last header".utf8)))
  }

  /// One 512-byte header of `type` before `records`, padded with `filler`.
  private func extraHeader(_ type: Character, _ records: Data, filler: UInt8 = 0) -> Data {
    var header = [UInt8](repeating: 0, count: 512)
    header.replaceSubrange(0..<5, with: Array("extra".utf8))
    header.replaceSubrange(257..<262, with: Array("ustar".utf8))
    header[156] = type.asciiValue ?? 0
    let padding = (512 - records.count % 512) % 512
    return TarHeaderPatch.apply(to: Data(header), size: Int64(records.count), time: 0) + records
      + Data(repeating: filler, count: padding)
  }

  func testPaddingThatIsNotZerosStays() throws {
    let plain = try sandbox.tarArchive(
      "plain.tar", of: try sandbox.tree(files), options: ["--format=ustar"])
    let archive = sandbox.root.appendingPathComponent("padded.tar")
    let header = extraHeader("x", TarPax.record("comment", "kept"), filler: 0x55)
    try (header + (try Data(contentsOf: plain))).write(to: archive)
    try sandbox.assertUpdates(archive, "a.txt", with: .random(3_000, seed: 4))
    XCTAssertEqual(try Data(contentsOf: archive).prefix(header.count), header)
  }

  func testARowOfHeadersWithoutAnEntryIsRefused() throws {
    let plain = try sandbox.tarArchive(
      "plain.tar", of: try sandbox.tree(files), options: ["--format=ustar"])
    let archive = sandbox.root.appendingPathComponent("many.tar")
    let header = extraHeader("g", TarPax.record("comment", "again"))
    let row = (0..<100).reduce(into: Data()) { data, _ in data.append(header) }
    try (row + (try Data(contentsOf: plain))).write(to: archive)
    try sandbox.assertRefuses(archive, "a.txt", .unsupported("too many tar header records"))
  }

  func testRecordsThatAreNotWellFormed() throws {
    // A length that ends inside its own field, one past every number, none.
    for text in ["1 path=zz\n", "9223372036854775807 path=zz\n", "0 a=b\n", " a=b\n", "-5 a=b\n"] {
      XCTAssertEqual(TarReader.parsePax(Data(text.utf8)), [:], text)
      XCTAssertThrowsError(try TarPax.updated(Data(text.utf8), size: 1, modified: Date()), text)
      let good = TarPax.record("path", "a")
      XCTAssertEqual(TarReader.parsePax(good + Data(text.utf8)), ["path": "a"], text)
    }
    // Read from the middle of a larger buffer, as a slice.
    let sliced = (Data("junk".utf8) + TarPax.record("path", "ñ")).dropFirst(4)
    XCTAssertEqual(TarReader.parsePax(sliced), ["path": "ñ"])
  }

  func testAHeaderTakesASizePastEightGigabytes() throws {
    var block = [UInt8](repeating: 0, count: 512)
    block.replaceSubrange(0..<5, with: Array("big.x".utf8))
    block.replaceSubrange(257..<262, with: Array("ustar".utf8))
    let size = TarUpdater.maxOctal + 12_345
    let patched = TarHeaderPatch.apply(to: Data(block), size: size, time: 1_700_000_000)
    let header = try XCTUnwrap(TarHeader(block: patched))
    XCTAssertEqual(header.size, size)
    XCTAssertEqual(header.modified, Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertEqual(header.name, "big.x")
  }

  func testACheckFindsAChangedBlock() throws {
    let archive = try sandbox.tarArchive(
      "flip.tar", of: try sandbox.tree(files), options: ["--format=ustar"])
    let changed = try sandbox.changedFile(.text("new"))
    let new = sandbox.root.appendingPathComponent("new.tar")
    var source: any ByteSource = try FileByteSource(url: archive)
    let outcome = try TarUpdater.rewrite(
      &source, replacing: "sub/b.txt", with: changed, modified: Date(), to: new,
      progress: { _ in })
    let handle = try FileHandle(forUpdating: new)
    // Inside the first entry, which is not the replaced one.
    XCTAssertGreaterThan(outcome.prefixLength, 0)
    try handle.seek(toOffset: 10)
    try handle.write(contentsOf: Data([0xFF]))
    try handle.close()
    var again: any ByteSource = try FileByteSource(url: archive)
    XCTAssertThrowsError(
      try TarUpdater.check(
        new, against: &again, outcome: outcome, file: changed, progress: { _ in })
    ) { error in
      XCTAssertEqual(error as? ArchiveUpdateError, .checkFailed("copied blocks differ"))
    }
  }
}
