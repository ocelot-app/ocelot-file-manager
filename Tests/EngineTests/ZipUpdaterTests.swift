import XCTest

final class ZipUpdaterTests: XCTestCase {
  private var sandbox: Sandbox!
  private let stamp = Date(timeIntervalSince1970: 1_700_000_000)

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private let files: [String: Data] = [
    "a.txt": .text("first file\n"),
    "sub/b.txt": .text(String(repeating: "compressible ", count: 400)),
    "sub/deep/c.bin": .random(5_000, seed: 3),
    "empty/": Data(),
    "z-last.txt": .text("the last entry\n"),
  ]

  /// Rewrites `archive` with `path` replaced and checks the result every
  /// way: Ocelot's check, its reader, and the system's `unzip`.
  @discardableResult
  private func update(
    _ archive: URL, _ path: String, with content: Data, updater: ZipUpdater = ZipUpdater(),
    expecting files: [String: Data]? = nil
  ) throws -> URL {
    let before = try ArchiveProbe.contents(of: archive, scratch: sandbox.root)
    let listingBefore = try ArchiveProbe.listing(of: archive)
    let changed = try sandbox.changedFile(content, named: "changed-\(UUID().uuidString)")
    let new = sandbox.root.appendingPathComponent("new-\(UUID().uuidString).zip")
    let entry = try ArchiveProbe.entry(path, in: archive)
    let outcome = try updater.rewrite(
      archive, replacing: entry, with: changed, modified: stamp, to: new, progress: { _ in })
    try ZipUpdater.check(
      new, against: archive, outcome: outcome, file: changed, scratch: sandbox.root,
      progress: { _ in })

    var expected = before
    expected[path] = content
    XCTAssertEqual(try ArchiveProbe.contents(of: new, scratch: sandbox.root), expected)
    let listingAfter = try ArchiveProbe.listing(of: new)
    XCTAssertEqual(listingAfter.count, listingBefore.count)
    for (old, now) in zip(listingBefore, listingAfter) where !old.hasPrefix(path + "|") {
      XCTAssertEqual(old, now)
    }
    let updated = try ArchiveProbe.entry(path, in: new)
    XCTAssertEqual(updated.size, Int64(content.count))
    // DOS time keeps even seconds.
    XCTAssertEqual(
      try XCTUnwrap(updated.modified).timeIntervalSince1970, stamp.timeIntervalSince1970,
      accuracy: 2)
    try runTool("/usr/bin/unzip", ["-tqq", new.path])
    return new
  }

  func testEveryEntryOfAPlainZipCanBeReplaced() throws {
    let archive = try sandbox.zipArchive("plain.zip", of: try sandbox.tree(files))
    for path in ["a.txt", "sub/b.txt", "sub/deep/c.bin", "z-last.txt"] {
      try update(archive, path, with: .random(3_000, seed: 9))
      try update(archive, path, with: Data())
      try update(archive, path, with: .text(String(repeating: "longer than before ", count: 900)))
    }
  }

  func testTwoUpdatesInARow() throws {
    let archive = try sandbox.zipArchive("twice.zip", of: try sandbox.tree(files))
    let once = try update(archive, "a.txt", with: .text("one"))
    let twice = try update(once, "sub/b.txt", with: .text("two"))
    let contents = try ArchiveProbe.contents(of: twice, scratch: sandbox.root)
    XCTAssertEqual(contents["a.txt"], .text("one"))
    XCTAssertEqual(contents["sub/b.txt"], .text("two"))
  }

  func testDataDescriptorsOfOtherEntriesStay() throws {
    let tree = try sandbox.tree(files)
    let forced = try sandbox.zipArchive("descriptors.zip", of: tree, options: ["-fd"])
    try update(forced, "sub/b.txt", with: .text("new"))
    // The system's Compress writes descriptors and AppleDouble entries.
    let ditto = sandbox.root.appendingPathComponent("ditto.zip")
    try runTool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", tree.path, ditto.path])
    try update(ditto, "sub/b.txt", with: .text("new"))
    try update(ditto, "a.txt", with: .random(70_000, seed: 1))
  }

  func testZip64ArchiveStaysZip64() throws {
    let archive = try sandbox.zipArchive("wide.zip", of: try sandbox.tree(files), options: ["-fz"])
    let new = try update(archive, "sub/b.txt", with: .text("new"))
    let handle = try FileHandle(forReadingFrom: new)
    defer { try? handle.close() }
    XCTAssertNotNil(try ZipLayout.read(handle, fileSize: try handle.seekToEnd()).wideEnd)
  }

  /// The ZIP64 fields for offsets and sizes, reached with small files by
  /// lowering the limit they start at.
  func testOffsetsAndSizesInZip64Fields() throws {
    let archive = try sandbox.zipArchive("small.zip", of: try sandbox.tree(files))
    var updater = ZipUpdater()
    updater.wideFrom = 600
    updater.wideEntryFrom = 600
    let new = try update(archive, "a.txt", with: .random(2_000, seed: 5), updater: updater)
    // And such an archive is updated again with the usual limits.
    try update(new, "z-last.txt", with: .text("again"))
    try update(new, "a.txt", with: .text("small again"))
  }

  func testAStoredEntryStaysStored() throws {
    let archive = try sandbox.zipArchive("stored.zip", of: try sandbox.tree(files), options: ["-0"])
    let new = try update(
      archive, "sub/b.txt", with: .text(String(repeating: "would compress ", count: 100)))
    guard
      case .zip(_, let method, _, _, let compressed, _) =
        try ArchiveProbe.entry("sub/b.txt", in: new).locator
    else { return XCTFail("not a zip entry") }
    XCTAssertEqual(method, 0)
    XCTAssertEqual(compressed, 1_500)
  }

  func testDataBeforeTheArchiveAndTheCommentStay() throws {
    let plain = try sandbox.zipArchive("inner.zip", of: try sandbox.tree(files))
    try runTool(
      "/bin/sh", ["-c", "printf 'the archive comment' | /usr/bin/zip -q -z '\(plain.path)'"])
    // A program in front, with the offsets corrected for it, as `zip -A` does.
    let stub = Data("#!/bin/sh\necho stub\n".utf8)
    let prefixed = sandbox.root.appendingPathComponent("sfx.zip")
    try (stub + Data(contentsOf: plain)).write(to: prefixed)
    try runTool("/usr/bin/zip", ["-q", "-A", prefixed.path])
    let new = try update(prefixed, "sub/b.txt", with: .text("new"))
    let bytes = try Data(contentsOf: new)
    XCTAssertEqual(bytes.prefix(stub.count), stub)
    XCTAssertEqual(bytes.suffix(19), Data("the archive comment".utf8))
  }

  func testDataAfterTheEndRecordIsRefused() throws {
    let archive = try sandbox.zipArchive("tail.zip", of: try sandbox.tree(files))
    let handle = try FileHandle(forWritingTo: archive)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data("signature".utf8))
    try handle.close()
    assertRefused(archive, "a.txt", .unsupported("data after the end record"))
  }

  /// An archive that passed 4 GB without ZIP64 holds offsets cut to 32
  /// bits: they read as an archive that begins 4 GB into the file. Its
  /// values are guesses, so nothing is built from them.
  func testAWrappedArchiveIsRefused() throws {
    let small = try sandbox.craftRawZip(
      "small.zip",
      entries: [(Data("a.txt".utf8), .text("first"), 0), (Data("b.txt".utf8), .text("second"), 0)])
    let wrapped = sandbox.root.appendingPathComponent("wrapped.zip")
    FileManager.default.createFile(atPath: wrapped.path, contents: nil)
    let handle = try FileHandle(forWritingTo: wrapped)
    // A hole: the file takes no room on the disk.
    try handle.seek(toOffset: 1 << 32)
    try handle.write(contentsOf: try Data(contentsOf: small))
    try handle.close()
    XCTAssertThrowsError(
      try ZipUpdater().rewrite(
        wrapped, replacing: try ArchiveProbe.entry("a.txt", in: small),
        with: try sandbox.changedFile(.text("x")), modified: stamp,
        to: sandbox.root.appendingPathComponent("never.zip"), progress: { _ in })
    ) { error in
      XCTAssertEqual(
        error as? ArchiveUpdateError, .unsupported("directory not where the end record says"))
    }
  }

  func testAnEncryptedZipIsRefused() throws {
    let tree = try sandbox.tree(files)
    let archive = try sandbox.zipArchive("locked.zip", of: tree)
    // One protected entry among plain ones is enough.
    try sandbox.tree(["secret.txt": .text("secret")], named: "more")
    try runTool(
      "/usr/bin/zip", ["-q", "-e", "-P", "password", archive.path, "secret.txt"],
      cwd: sandbox.root.appendingPathComponent("more"))
    assertRefused(archive, "a.txt", .encrypted)
  }

  func testADuplicateNameIsRefused() throws {
    let archive = try sandbox.craftZip(
      "twins.zip",
      entries: [
        ("a.txt", .text("one"), nil, nil), ("b.txt", .text("b"), nil, nil),
        ("a.txt", .text("two"), nil, nil),
      ])
    assertRefused(archive, "a.txt", .duplicateName)
  }

  func testANameInAnOldEncodingKeepsItsBytes() throws {
    // "é.txt" in CP437 (0x82), without the UTF-8 flag.
    let name = Data([0x82]) + Data(".txt".utf8)
    let archive = try sandbox.craftRawZip(
      "cp437.zip", entries: [(name, .text("old"), 0), (Data("other.txt".utf8), .text("o"), 0)])
    XCTAssertNotNil(try ArchiveProbe.index(of: archive).entry(at: "é.txt"))
    let new = try update(archive, "é.txt", with: .text("new content"))
    let bytes = try Data(contentsOf: new)
    XCTAssertEqual(bytes.ranges(of: name).count, 2, "the local and the central header")
  }

  func testNamesThatDifferByCaseAreTwoEntries() throws {
    let archive = try sandbox.craftZip(
      "case.zip",
      entries: [("a.txt", .text("lower"), nil, nil), ("A.txt", .text("upper"), nil, nil)])
    let new = try update(archive, "A.txt", with: .text("UPPER"))
    XCTAssertEqual(
      try ArchiveProbe.contents(of: new, scratch: sandbox.root),
      ["a.txt": .text("lower"), "A.txt": .text("UPPER")])
  }

  func testExtraFieldsOfTheChangedEntry() throws {
    let kept = ZipExtra.Field(id: 0x7875, data: Data([1, 4, 0xF5, 1, 0, 0, 4, 20, 0, 0, 0]))
    let jar = ZipExtra.Field(id: 0xCAFE, data: Data())
    let time = ZipExtra.Field(id: 0x5455, data: Data([0x03, 1, 0, 0, 0, 2, 0, 0, 0]))
    let old = ZipExtra.Field(id: 0x5855, data: Data([1, 0, 0, 0, 2, 0, 0, 0, 0xF5, 1, 20, 0]))
    let ntfs = ZipExtra.Field(id: 0x000A, data: Data(count: 32))
    let unknown = ZipExtra.Field(id: 0x4242, data: Data([9, 9]))
    let wide = ZipExtra.Field(id: 0x0001, data: Data(count: 16))
    let carried = ZipUpdater.carried(
      [wide, kept, jar, time, old, ntfs, unknown], time: 0x0102_0304)
    XCTAssertEqual(carried.map(\.id), [0x7875, 0xCAFE, 0x5455, 0x5855])
    XCTAssertEqual(carried[2].data, Data([0x03, 4, 3, 2, 1, 4, 3, 2, 1]))
    XCTAssertEqual(carried[3].data, Data([4, 3, 2, 1, 4, 3, 2, 1, 0xF5, 1, 20, 0]))
    // A date the fields cannot hold: they are dropped, not left with the old one.
    XCTAssertEqual(ZipUpdater.carried([kept, time, old], time: nil).map(\.id), [0x7875])
  }

  func testTheChangedEntryKeepsItsPermissions() throws {
    let tree = try sandbox.tree(["run.sh": .text("#!/bin/sh\n"), "b.txt": .text("b")])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: tree.appendingPathComponent("run.sh").path)
    let archive = try sandbox.zipArchive("exec.zip", of: tree)
    let new = try update(archive, "run.sh", with: .text("#!/bin/sh\necho new\n"))
    XCTAssertTrue(try ArchiveProbe.entry("run.sh", in: new).isExecutable)
  }

  /// The first entry's data holds another entry's whole record: cut there,
  /// the first entry would lose the rest of its data.
  func testOverlappingEntriesAreRefused() throws {
    let inner = Data("b.txt".utf8)
    let content = Data.text("inner")
    var record = Data()
    record.appendLE(UInt32(0x0403_4B50))
    for value in [20, 0, 0, 0, 0x5821] as [UInt16] { record.appendLE(value) }
    record.appendLE(CRC32.checksum(content))
    for _ in 0..<2 { record.appendLE(UInt32(content.count)) }
    record.appendLE(UInt16(inner.count))
    record.appendLE(UInt16(0))
    record += inner + content
    let outer = Data.text("before") + record + Data.text("after")
    let archive = try sandbox.craftRawZip(
      "overlap.zip",
      entries: [
        (Data("a.bin".utf8), outer, 0), (inner, content, 0), (Data("c".utf8), .text("c"), 0),
      ])
    // The directory's second record is led to the one inside the first entry.
    var bytes = try Data(contentsOf: archive)
    let inside = UInt32(30 + 5 + 6)
    let second = try XCTUnwrap(bytes.ranges(of: inner).last).lowerBound - 4
    bytes.putLE(inside, at: second)
    try bytes.write(to: archive)
    XCTAssertEqual(
      try ArchiveProbe.contents(of: archive, scratch: sandbox.root),
      ["a.bin": outer, "b.txt": content, "c": .text("c")])
    for path in ["a.bin", "b.txt", "c"] {
      assertRefused(archive, path, .unsupported("entries overlap"))
    }
  }

  /// What follows the replaced entry's data and is no part of it.
  func testDataBetweenEntriesIsNotDropped() throws {
    func archive(_ name: String, gap: Data) throws -> URL {
      let url = try sandbox.craftRawZip(
        name, entries: [(Data("a.txt".utf8), .text("aaa"), 0), (Data("z.txt".utf8), .text("z"), 0)])
      var bytes = try Data(contentsOf: url)
      let directory = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4B, 1, 2]))).lowerBound
      bytes.insert(contentsOf: gap, at: directory)
      bytes.putLE(UInt32(directory + gap.count), at: bytes.count - 6)
      try bytes.write(to: url)
      return url
    }
    let signed = try archive("signed.zip", gap: .text("a signing block"))
    assertRefused(signed, "z.txt", .unsupported("data between entries"))
    // Beside another entry it is copied with it.
    let new = try update(signed, "a.txt", with: .text("new"))
    XCTAssertNotNil(try Data(contentsOf: new).range(of: Data("a signing block".utf8)))
    try update(try archive("padded.zip", gap: Data(count: 4_000)), "z.txt", with: .text("new"))
  }

  /// The most entries an archive holds without ZIP64. Its count looks like
  /// the mark for ZIP64, and there is none.
  func testAsManyEntriesAsFitWithoutZip64() throws {
    let entries = (0..<65_535).map { (name: Data("\($0)".utf8), data: Data(), flags: UInt16(0)) }
    let archive = try sandbox.craftRawZip("full.zip", entries: entries)
    XCTAssertEqual(try ZipReader(fileURL: archive).readEntries().count, 65_535)
    let new = sandbox.root.appendingPathComponent("new.zip")
    let changed = try sandbox.changedFile(.text("content"))
    let outcome = try ZipUpdater().rewrite(
      archive, replacing: try ArchiveProbe.entry("777", in: archive), with: changed,
      modified: stamp, to: new, progress: { _ in })
    try ZipUpdater.check(
      new, against: archive, outcome: outcome, file: changed, scratch: sandbox.root,
      progress: { _ in })
    XCTAssertEqual(try ZipReader(fileURL: new).readEntries().count, 65_535)
  }

  /// A comment or an attribute of another entry is compared too.
  func testACheckFindsAChangedDirectoryRecord() throws {
    let archive = try sandbox.craftRawZip(
      "flip.zip",
      entries: [(Data("a.txt".utf8), .text("a"), 0), (Data("b.txt".utf8), .text("b"), 0)])
    let changed = try sandbox.changedFile(.text("new"))
    let new = sandbox.root.appendingPathComponent("new.zip")
    let outcome = try ZipUpdater().rewrite(
      archive, replacing: try ArchiveProbe.entry("a.txt", in: archive), with: changed,
      modified: stamp, to: new, progress: { _ in })
    let good = try Data(contentsOf: new)
    let records = good.ranges(of: Data([0x50, 0x4B, 1, 2])).map(\.lowerBound)
    XCTAssertEqual(records.count, 2)
    // Internal attributes, which no reader shows.
    for (index, record) in records.enumerated() {
      var bytes = good
      bytes[record + 36] ^= 1
      try bytes.write(to: new)
      XCTAssertThrowsError(
        try ZipUpdater.check(
          new, against: archive, outcome: outcome, file: changed, scratch: sandbox.root,
          progress: { _ in })
      ) { error in
        XCTAssertEqual(
          error as? ArchiveUpdateError, .checkFailed("directory record \(index) differs"))
      }
    }
  }

  func testACheckFindsAChangedByte() throws {
    let archive = try sandbox.zipArchive("flip.zip", of: try sandbox.tree(files))
    let changed = try sandbox.changedFile(.text("new"))
    let new = sandbox.root.appendingPathComponent("new.zip")
    let entry = try ArchiveProbe.entry("sub/b.txt", in: archive)
    let outcome = try ZipUpdater().rewrite(
      archive, replacing: entry, with: changed, modified: stamp, to: new, progress: { _ in })
    // One byte of another entry's data, flipped after the rewrite.
    let other = try XCTUnwrap(
      outcome.regions.first { $0.index != outcome.target && $0.length > 40 })
    let handle = try FileHandle(forUpdating: new)
    try handle.seek(toOffset: other.newOffset + other.length - 1)
    let byte = try XCTUnwrap(try handle.read(upToCount: 1)?.first)
    try handle.seek(toOffset: other.newOffset + other.length - 1)
    try handle.write(contentsOf: Data([byte ^ 0xFF]))
    try handle.close()
    XCTAssertThrowsError(
      try ZipUpdater.check(
        new, against: archive, outcome: outcome, file: changed, scratch: sandbox.root,
        progress: { _ in })
    ) { error in
      XCTAssertEqual(error as? ArchiveUpdateError, .checkFailed("copied bytes differ"))
    }
  }

  private func assertRefused(
    _ archive: URL, _ path: String, _ expected: ArchiveUpdateError, line: UInt = #line
  ) {
    let new = sandbox.root.appendingPathComponent("refused-\(UUID().uuidString).zip")
    XCTAssertThrowsError(
      try ZipUpdater().rewrite(
        archive, replacing: try ArchiveProbe.entry(path, in: archive),
        with: try sandbox.changedFile(.text("x")), modified: stamp, to: new, progress: { _ in }),
      line: line
    ) { error in
      XCTAssertEqual(error as? ArchiveUpdateError, expected, line: line)
    }
  }
}

extension Sandbox {
  /// A stored zip with names given as bytes and a chosen flags field, for
  /// names in encodings the string-based fixture cannot write.
  func craftRawZip(_ name: String, entries: [(name: Data, data: Data, flags: UInt16)]) throws -> URL
  {
    var file = Data()
    var central = Data()
    for entry in entries {
      let crc = CRC32.checksum(entry.data)
      let offset = UInt32(file.count)
      var shared = Data()
      shared.appendLE(UInt16(20))
      shared.appendLE(entry.flags)
      shared.appendLE(UInt16(0))  // stored
      shared.appendLE(UInt16(0))  // time
      shared.appendLE(UInt16(0x5821))  // a date in 2024
      shared.appendLE(crc)
      shared.appendLE(UInt32(entry.data.count))
      shared.appendLE(UInt32(entry.data.count))
      shared.appendLE(UInt16(entry.name.count))
      var local = Data()
      local.appendLE(UInt32(0x0403_4B50))
      local.append(shared)
      local.appendLE(UInt16(0))
      file.append(local + entry.name + entry.data)
      var header = Data()
      header.appendLE(UInt32(0x0201_4B50))
      header.appendLE(UInt16(20))
      header.append(shared)
      header.append(Data(count: 12))  // extra, comment, disk, attributes
      header.appendLE(offset)
      central.append(header + entry.name)
    }
    var end = Data()
    end.appendLE(UInt32(0x0605_4B50))
    end.appendLE(UInt32(0))
    end.appendLE(UInt16(entries.count))
    end.appendLE(UInt16(entries.count))
    end.appendLE(UInt32(central.count))
    end.appendLE(UInt32(file.count))
    end.appendLE(UInt16(0))
    let url = root.appendingPathComponent(name)
    try (file + central + end).write(to: url)
    return url
  }
}
