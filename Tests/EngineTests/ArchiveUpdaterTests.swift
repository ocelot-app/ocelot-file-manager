import XCTest

/// The steps around the writers: what is refused before anything is
/// written, and what the swap keeps of the old archive.
final class ArchiveUpdaterTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private var files: [String: Data] {
    [
      "a.txt": .text("first file\n"), "sub/b.txt": .text("second file\n"),
      "c.bin": .random(9_000, seed: 1),
    ]
  }

  private func zip(_ name: String = "docs.zip", files: [String: Data]? = nil) throws -> URL {
    try sandbox.zipArchive(name, of: try sandbox.tree(files ?? self.files, named: "src-\(name)"))
  }

  private func mark(_ path: String, in archive: URL) throws -> ArchiveEntryMark {
    ArchiveEntryMark(try ArchiveProbe.entry(path, in: archive))
  }

  // MARK: The archive is not what it was

  func testAChangedEntryIsRefused() throws {
    let archive = try zip()
    let old = try mark("a.txt", in: archive)
    try FileManager.default.removeItem(at: archive)
    var other = files
    other["a.txt"] = .text("written by somebody else")
    _ = try zip(files: other)
    try sandbox.assertRefuses(archive, "a.txt", .entryChanged, mark: old)
    // The entry is gone, or the file is no archive any more.
    try sandbox.assertRefuses(archive, "gone.txt", .entryChanged, mark: old)
    try Data("plain text now".utf8).write(to: archive)
    try sandbox.assertRefuses(archive, "a.txt", .entryChanged, mark: old)
  }

  func testAMissingArchiveIsRefused() throws {
    let archive = try zip()
    let old = try mark("a.txt", in: archive)
    try FileManager.default.removeItem(at: archive)
    try sandbox.assertRefuses(archive, "a.txt", .archiveMissing, mark: old)
    // A folder took its place.
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
    let changed = try sandbox.changedFile(.text("x"))
    XCTAssertThrowsError(
      try ArchiveUpdater().update(
        .init(archive: archive, entryPath: "a.txt", expected: old, file: changed))
    ) { XCTAssertEqual($0 as? ArchiveUpdateError, .archiveMissing) }
  }

  func testArchiveChangedDuringTheUpdate() throws {
    let archive = try zip()
    var updater = ArchiveUpdater()
    let replacement = Data("somebody saved the archive meanwhile".utf8)
    updater.afterBuild = { try? replacement.write(to: archive) }
    let changed = try sandbox.changedFile(.text("x"))
    XCTAssertThrowsError(
      try updater.update(
        .init(
          archive: archive, entryPath: "a.txt", expected: try mark("a.txt", in: archive),
          file: changed))
    ) { XCTAssertEqual($0 as? ArchiveUpdateError, .archiveChangedMeanwhile) }
    XCTAssertEqual(try Data(contentsOf: archive), replacement)
    XCTAssertEqual(sandbox.leftovers(beside: archive), [])
  }

  func testTwoUpdatesInARow() throws {
    let archive = try zip()
    let changed = try sandbox.changedFile(.text("first save"))
    let first = try ArchiveUpdater().update(
      .init(
        archive: archive, entryPath: "a.txt", expected: try mark("a.txt", in: archive),
        file: changed))
    // The next save goes in with what the first update returned, nothing read again.
    try Data("second save, longer".utf8).write(to: changed)
    let second = try ArchiveUpdater().update(
      .init(archive: archive, entryPath: "a.txt", expected: first, file: changed))
    XCTAssertEqual(second, try mark("a.txt", in: archive))
    XCTAssertEqual(
      try ArchiveProbe.contents(of: archive, scratch: sandbox.root)["a.txt"],
      Data("second save, longer".utf8))
    // The mark from before the first update no longer fits.
    try sandbox.assertRefuses(archive, "a.txt", .entryChanged, mark: first)
  }

  func testTwoFilesOfOneArchive() throws {
    let archive = try zip()
    let markA = try mark("a.txt", in: archive)
    let markB = try mark("sub/b.txt", in: archive)
    let fileA = try sandbox.changedFile(.text("new a"), named: "new-a")
    let fileB = try sandbox.changedFile(.text("new b"), named: "new-b")
    // Each was opened before either update: the second one's mark still fits.
    _ = try ArchiveUpdater().update(
      .init(archive: archive, entryPath: "a.txt", expected: markA, file: fileA))
    _ = try ArchiveUpdater().update(
      .init(archive: archive, entryPath: "sub/b.txt", expected: markB, file: fileB))
    let contents = try ArchiveProbe.contents(of: archive, scratch: sandbox.root)
    XCTAssertEqual(contents["a.txt"], Data("new a".utf8))
    XCTAssertEqual(contents["sub/b.txt"], Data("new b".utf8))
    XCTAssertEqual(contents["c.bin"], files["c.bin"])
  }

  // MARK: Refused before writing

  func testNoSpaceIsRefusedBeforeWriting() throws {
    let archive = try zip()
    let full = VolumeSpace(available: { _ in 4_096 }, clones: { _ in false })
    let size = Int64(try Data(contentsOf: archive).count)
    let changed = try sandbox.changedFile(.text("changed"))
    XCTAssertThrowsError(
      try ArchiveUpdater(space: full).update(
        .init(
          archive: archive, entryPath: "a.txt", expected: try mark("a.txt", in: archive),
          file: changed))
    ) { error in
      guard case .noSpace(let shortfall) = error as? ArchiveUpdateError else {
        return XCTFail("\(error)")
      }
      // Room for the whole old archive and the changed file is asked for.
      XCTAssertGreaterThanOrEqual(shortfall.needed, size)
      XCTAssertEqual(shortfall.available, 4_096)
    }
    XCTAssertEqual(sandbox.leftovers(beside: archive), [])
  }

  func testAReadOnlyArchiveIsRefused() throws {
    let archive = try zip()
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: archive.path)
    try sandbox.assertRefuses(archive, "a.txt", .readOnlyArchive)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: archive.path)
    // Locked in the file's information window.
    var locked = URLResourceValues()
    locked.isUserImmutable = true
    var target = archive
    try target.setResourceValues(locked)
    defer {
      locked.isUserImmutable = false
      try? target.setResourceValues(locked)
    }
    try sandbox.assertRefuses(archive, "a.txt", .readOnlyArchive)
  }

  func testAReadOnlyFolderIsRefused() throws {
    let folder = try sandbox.dir("locked")
    let archive = folder.appendingPathComponent("docs.zip")
    try FileManager.default.moveItem(at: try zip(), to: archive)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }
    try sandbox.assertRefuses(archive, "a.txt", .readOnlyFolder)
  }

  func testAnEncryptedZipIsRefused() throws {
    let tree = try sandbox.tree(files)
    let archive = try sandbox.zipArchive("secret.zip", of: tree, options: ["-e", "-P", "pw"])
    // The mark is read from the listing: an encrypted entry is listed, not opened.
    try sandbox.assertRefuses(archive, "a.txt", .encrypted)
    // One encrypted entry is enough: nothing unencrypted goes in beside it.
    let mixed = try zip("mixed.zip")
    try runTool("/usr/bin/zip", ["-q", "-e", "-P", "pw", mixed.path, "c.bin"], cwd: tree)
    try sandbox.assertRefuses(mixed, "a.txt", .encrypted)
  }

  // MARK: Cancel and leftovers

  func testCancelLeavesTheArchiveAndNoLeftovers() async throws {
    let archive = try zip()
    let before = try Data(contentsOf: archive)
    var updater = ArchiveUpdater()
    updater.afterBuild = { withUnsafeCurrentTask { $0?.cancel() } }
    let request = ArchiveUpdater.Request(
      archive: archive, entryPath: "a.txt", expected: try mark("a.txt", in: archive),
      file: try sandbox.changedFile(.text("changed")))
    let run = Task { [updater] in try updater.update(request) }
    do {
      _ = try await run.value
      XCTFail("a cancelled update finished")
    } catch {
      XCTAssertTrue(error is CancellationError, "\(error)")
    }
    XCTAssertEqual(try Data(contentsOf: archive), before)
    XCTAssertEqual(sandbox.leftovers(beside: archive), [])
  }

  func testACrashLeftoverIsNotedForTheSweep() throws {
    let notes = try sandbox.dir("notes")
    StagingLedger.folder = notes
    defer { StagingLedger.folder = nil }
    let archive = try zip()
    let folder = archive.deletingLastPathComponent()
    let noted = LockedList<String>()
    var updater = ArchiveUpdater()
    // While the new archive exists, a note names its hidden folder.
    updater.afterBuild = {
      let files =
        (try? FileManager.default.contentsOfDirectory(at: notes, includingPropertiesForKeys: nil))
        ?? []
      for file in files {
        guard let data = try? Data(contentsOf: file),
          let entry = try? JSONDecoder().decode(StagingLedger.Entry.self, from: data)
        else { continue }
        noted.append(entry.path)
      }
    }
    try sandbox.assertUpdates(archive, "a.txt", with: .text("changed"), updater: updater)
    XCTAssertEqual(noted.items.count, 1)
    let item = URL(fileURLWithPath: try XCTUnwrap(noted.items.first))
    XCTAssertTrue(StagingLedger.isStagingName(item.lastPathComponent))
    XCTAssertEqual(
      item.deletingLastPathComponent().resolvingSymlinksInPath().path,
      folder.resolvingSymlinksInPath().path)
    // Done: the note is crossed out.
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: notes.path), [])
  }

  // MARK: What the swap keeps

  func testALinkToTheArchiveStaysALink() throws {
    let archive = try zip()
    let link = sandbox.root.appendingPathComponent("link.zip")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: archive)
    let changed = try sandbox.changedFile(.text("through the link"))
    _ = try ArchiveUpdater().update(
      .init(
        archive: link, entryPath: "a.txt", expected: try mark("a.txt", in: archive),
        file: changed))
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: link.path), archive.path)
    XCTAssertEqual(
      try ArchiveProbe.contents(of: archive, scratch: sandbox.root)["a.txt"],
      Data("through the link".utf8))
  }

  func testTheArchiveKeepsItsAttributes() throws {
    let archive = try zip()
    let created = Date(timeIntervalSince1970: 1_500_000_000)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o640, .creationDate: created], ofItemAtPath: archive.path)
    // The attribute the system keeps a file's tags in, and one of another app.
    let attributes: [String: Data] = [
      "com.apple.metadata:_kMDItemUserTags": try PropertyListSerialization.data(
        fromPropertyList: ["Red\n6", "Work"], format: .binary, options: 0),
      "app.getocelot.test-note": Data("kept".utf8),
    ]
    for (name, value) in attributes {
      XCTAssertEqual(
        value.withUnsafeBytes { setxattr(archive.path, name, $0.baseAddress, $0.count, 0, 0) }, 0)
    }
    try QuarantineMark.put(
      QuarantineMark.download(from: URL(fileURLWithPath: "/example")), on: archive)
    let before = try XCTUnwrap(FSIdentity.Fingerprint.of(archive))

    try sandbox.assertUpdates(archive, "a.txt", with: .text("changed"))

    let facts = try FileManager.default.attributesOfItem(atPath: archive.path)
    XCTAssertEqual(facts[.posixPermissions] as? Int, 0o640)
    XCTAssertEqual(facts[.creationDate] as? Date, created)
    for (name, value) in attributes {
      var buffer = [UInt8](repeating: 0, count: 256)
      let length = getxattr(archive.path, name, &buffer, buffer.count, 0, 0)
      XCTAssertEqual(Data(buffer.prefix(max(length, 0))), value, name)
    }
    XCTAssertNotNil(try QuarantineMark.properties(of: archive))
    // Another file with another date: caches keyed by date and size see the change.
    let after = try XCTUnwrap(FSIdentity.Fingerprint.of(archive))
    XCTAssertNotEqual(after.inode, before.inode)
    XCTAssertGreaterThan(try XCTUnwrap(after.modified), try XCTUnwrap(before.modified))
  }

  /// An update that leaves the size as it was still changes the date.
  func testAnUpdateOfTheSameSizeChangesTheDate() throws {
    let stored = try sandbox.zipArchive(
      "stored.zip", of: try sandbox.tree(["a.txt": .text("12345")]), options: ["-0"])
    // A date ahead of now: the update's own "now" would not be later.
    let ahead = Date().addingTimeInterval(3_600)
    try FileManager.default.setAttributes([.modificationDate: ahead], ofItemAtPath: stored.path)
    let before = try XCTUnwrap(FSIdentity.Fingerprint.of(stored))
    try sandbox.assertUpdates(stored, "a.txt", with: .text("54321"))
    let after = try XCTUnwrap(FSIdentity.Fingerprint.of(stored))
    XCTAssertEqual(after.size, before.size)
    XCTAssertGreaterThan(try XCTUnwrap(after.modified), try XCTUnwrap(before.modified))
  }

  // MARK: Kinds of archive

  func testAnArchiveInsideAnArchiveIsAFile() throws {
    let inner = try zip("inner.zip")
    var outerFiles = files
    outerFiles["inner.zip"] = try Data(contentsOf: inner)
    let outer = try zip("outer.zip", files: outerFiles)
    // The archive inside is one entry: replaced as a whole, like any file.
    try sandbox.assertUpdates(inner, "a.txt", with: .text("changed inside"))
    try sandbox.assertUpdates(outer, "inner.zip", with: try Data(contentsOf: inner))
  }

  /// The writer follows what the file is, not what it is called.
  func testATarNamedZip() throws {
    let archive = try sandbox.tarArchive(
      "really-a-tar.zip", of: try sandbox.tree(files), options: ["--format=ustar"])
    try sandbox.assertUpdates(archive, "sub/b.txt", with: .text("changed"))
    XCTAssertEqual(try ArchiveFormat.detect(fileURL: archive), .tar)
  }

  func testASignedJarIsRefused() throws {
    var signed = files
    signed["META-INF/MANIFEST.MF"] = .text("Manifest-Version: 1.0\n")
    signed["META-INF/SIGNER.SF"] = .text("Signature-Version: 1.0\n")
    signed["META-INF/SIGNER.RSA"] = .random(64, seed: 7)
    let jar = try zip("app.jar", files: signed)
    try sandbox.assertRefuses(jar, "a.txt", .signed)
    // Without a signature a jar is a zip like any other.
    signed["META-INF/SIGNER.SF"] = nil
    signed["META-INF/SIGNER.RSA"] = nil
    try sandbox.assertUpdates(
      try zip("plain.jar", files: signed), "a.txt", with: .text("patched"))
  }

  // MARK: What the archive holds already

  func testAnEntryThatHoldsTheFileAlready() throws {
    let same = try sandbox.changedFile(try XCTUnwrap(files["a.txt"]), named: "same")
    let sameSize = try sandbox.changedFile(.text("other fil\n\n"), named: "same-size")
    let updater = ArchiveUpdater()
    let tar = try sandbox.tarArchive(
      "docs.tar.gz", of: try sandbox.tree(files, named: "src-tar"), options: ["-z"])
    for archive in [try zip(), tar] {
      XCTAssertEqual(
        try updater.entryHolding(same, archive: archive, entryPath: "a.txt"),
        try mark("a.txt", in: archive))
      XCTAssertNil(try updater.entryHolding(sameSize, archive: archive, entryPath: "a.txt"))
      XCTAssertNil(try updater.entryHolding(same, archive: archive, entryPath: "c.bin"))
      XCTAssertNil(try updater.entryHolding(same, archive: archive, entryPath: "gone"))
    }
    let gone = sandbox.root.appendingPathComponent("gone.zip")
    XCTAssertNil(try updater.entryHolding(same, archive: gone, entryPath: "a.txt"))
  }

  /// A zip's local time gives another date in another time zone; the entry
  /// is the same one.
  func testAnotherTimeZoneIsNoOtherEntry() throws {
    let archive = try zip()
    let now = try mark("a.txt", in: archive)
    let elsewhere = ArchiveEntryMark(
      size: now.size, modified: now.modified.map { $0 + 7_200 }, crc32: now.crc32)
    XCTAssertTrue(now.isSameEntry(as: elsewhere))
    let changed = try sandbox.changedFile(.text("x"))
    _ = try ArchiveUpdater().update(
      .init(archive: archive, entryPath: "a.txt", expected: elsewhere, file: changed))
    // A tar has no checksum, and its dates have no zone: there the date counts.
    let dated = ArchiveEntryMark(size: 1, modified: 5, crc32: nil)
    XCTAssertFalse(dated.isSameEntry(as: ArchiveEntryMark(size: 1, modified: 6, crc32: nil)))
  }

  // MARK: Permissions and room

  /// An access list that forbids removal: the old file could not be
  /// replaced, and a copy of it with the same list could not be removed.
  func testAnArchiveThatMayNotBeRemovedIsRefused() throws {
    let archive = try zip()
    try runTool("/bin/chmod", ["+a", "everyone deny delete", archive.path])
    defer { _ = try? runTool("/bin/chmod", ["-N", archive.path]) }
    let folder = archive.deletingLastPathComponent()
    // The folder's owner may remove what is in it unless its list says no too.
    try runTool("/bin/chmod", ["+a", "everyone deny delete_child", folder.path])
    defer { _ = try? runTool("/bin/chmod", ["-N", folder.path]) }
    try sandbox.assertRefuses(archive, "a.txt", .readOnlyArchive)
  }

  func testAFailedUpdateRemovesACopyWithAnAccessList() throws {
    let archive = try zip()
    try runTool("/bin/chmod", ["+a", "everyone deny delete", archive.path])
    defer { _ = try? runTool("/bin/chmod", ["-N", archive.path]) }
    var updater = ArchiveUpdater()
    updater.afterBuild = { try? Data("somebody saved it".utf8).write(to: archive) }
    let changed = try sandbox.changedFile(.text("x"))
    let known = try mark("a.txt", in: archive)
    _ = try? updater.update(
      .init(archive: archive, entryPath: "a.txt", expected: known, file: changed))
    XCTAssertEqual(sandbox.leftovers(beside: archive), [])
  }

  func testAPrivateArchiveStaysPrivateWhileItIsBuilt() throws {
    let archive = try zip()
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
    let folder = archive.deletingLastPathComponent()
    let modes = Collected<Int>()
    var updater = ArchiveUpdater()
    updater.afterBuild = {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
      for name in names where StagingLedger.isStagingName(name) {
        let facts = try? FileManager.default.attributesOfItem(
          atPath: folder.appendingPathComponent(name).path)
        modes.add(facts?[.posixPermissions] as? Int ?? -1)
      }
    }
    try sandbox.assertUpdates(archive, "a.txt", with: .text("secret"), updater: updater)
    XCTAssertEqual(modes.values, [0o700])
    let facts = try FileManager.default.attributesOfItem(atPath: archive.path)
    XCTAssertEqual(facts[.posixPermissions] as? Int, 0o600)
  }

  /// A small compressed tar can hold a very large stream, and the stream
  /// is written out before it is compressed again.
  func testACompressedTarAsksForItsUnpackedSize() throws {
    let zeros = Data(count: 8 << 20)
    let tree = try sandbox.tree(["a.txt": .text("a"), "zeros": zeros], named: "zeros")
    for (suffix, option, streams) in [("tar.gz", "-z", 1), ("tar.bz2", "-j", 2)] {
      let archive = try sandbox.tarArchive("zeros.\(suffix)", of: tree, options: [option])
      let little = VolumeSpace(available: { _ in 1 << 20 }, clones: { _ in false })
      let changed = try sandbox.changedFile(.text("x"))
      XCTAssertThrowsError(
        try ArchiveUpdater(space: little).update(
          .init(
            archive: archive, entryPath: "a.txt", expected: try mark("a.txt", in: archive),
            file: changed))
      ) { error in
        guard case .noSpace(let shortfall) = error as? ArchiveUpdateError else {
          return XCTFail("\(error)")
        }
        XCTAssertGreaterThanOrEqual(shortfall.needed, Int64(zeros.count * streams), suffix)
      }
    }
  }

  // MARK: Listings kept in memory

  /// A link's own date and size do not change with the archive behind it.
  /// An old listing would hand out bytes from the middle of the archive, and
  /// saving them would put them in the place of the entry.
  func testAnArchiveBehindALinkIsListedAgainAfterAnUpdate() throws {
    let files: [String: Data] = [
      "a.txt": .text("a"), "b.txt": .text("bb"),
      "c.txt": .text(String(repeating: "c", count: 3_000)),
      "d.txt": .text("dddd"),
    ]
    let tree = try sandbox.tree(files, named: "linked")
    for (suffix, options) in [("tar", []), ("tar.gz", ["-z"])] {
      let real = try sandbox.tarArchive("real.\(suffix)", of: tree, options: options)
      let link = sandbox.root.appendingPathComponent("link.\(suffix)")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
      let cache = ArchiveIndexCache(capacity: 4)
      let before = try cache.open(link)
      _ = try ArchiveUpdater().update(
        .init(
          archive: link, entryPath: "a.txt", expected: try mark("a.txt", in: real),
          file: try sandbox.changedFile(.random(5_000, seed: 9))))
      XCTAssertThrowsError(try before.checkIsSameFile(), suffix)
      let after = try cache.open(link)
      let entry = try XCTUnwrap(after.index.entry(at: "c.txt"))
      let out = sandbox.root.appendingPathComponent("c-\(suffix)")
      try after.reader.extract(entry, to: out, password: nil, progress: { _ in })
      XCTAssertEqual(try Data(contentsOf: out), files["c.txt"], suffix)
    }
  }

  // MARK: Saving beside the archive

  func testSaveCopyNeverReplaces() throws {
    let folder = try sandbox.dir("beside")
    let changed = try sandbox.changedFile(.text("changed"))
    let first = try ArchiveUpdater.saveCopy(of: changed, named: "report.txt", in: folder).file
    XCTAssertEqual(first.lastPathComponent, "report.txt")
    try Data("the user's own file".utf8).write(to: first)
    let second = try ArchiveUpdater.saveCopy(of: changed, named: "report.txt", in: folder).file
    XCTAssertEqual(second.lastPathComponent, "report 2.txt")
    XCTAssertEqual(try Data(contentsOf: first), Data("the user's own file".utf8))
    XCTAssertEqual(try Data(contentsOf: second), Data("changed".utf8))
    // The folder is gone: the caller hears it and asks for another one.
    XCTAssertThrowsError(
      try ArchiveUpdater.saveCopy(
        of: changed, named: "report.txt", in: folder.appendingPathComponent("gone")))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
      ["report 2.txt", "report.txt"], "nothing half made is left")
  }

  func testALaterSaveTakesThePlaceOfTheFileMadeBefore() throws {
    let folder = try sandbox.dir("beside")
    let changed = try sandbox.changedFile(.text("first"))
    let saved = try ArchiveUpdater.saveCopy(of: changed, named: "report.txt", in: folder)
    let tag = Data("a tag".utf8)
    let name = "app.getocelot.test"
    XCTAssertEqual(
      tag.withUnsafeBytes { setxattr(saved.file.path, name, $0.baseAddress, tag.count, 0, 0) }, 0)
    try Data("second".utf8).write(to: changed)
    // A locked file gives a locked copy, which cannot be renamed as it is.
    XCTAssertEqual(lchflags(changed.path, UInt32(UF_IMMUTABLE)), 0)
    defer { lchflags(changed.path, 0) }
    let again = try XCTUnwrap(try ArchiveUpdater.replace(saved, with: changed))
    XCTAssertEqual(again.file, saved.file)
    XCTAssertEqual(try Data(contentsOf: again.file), Data("second".utf8))
    XCTAssertEqual(getxattr(again.file.path, name, nil, 0, 0, 0), tag.count)
    // The user worked in it: not ours to replace any more.
    try Data("the user's own text".utf8).write(to: again.file)
    XCTAssertNil(try ArchiveUpdater.replace(again, with: changed))
    XCTAssertEqual(try Data(contentsOf: again.file), Data("the user's own text".utf8))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder.path), ["report.txt"])
  }
}

/// Values noted from a closure that may run on any thread.
final class Collected<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var stored: [Value] = []

  func add(_ value: Value) {
    lock.lock()
    defer { lock.unlock() }
    stored.append(value)
  }

  var values: [Value] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
