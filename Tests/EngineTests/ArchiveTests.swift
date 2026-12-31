import CommonCrypto
import XCTest

/// Archives as folders. Fixtures are built here with the tools every
/// macOS ships (`ditto`, `zip`, `tar`) or by hand (hostile zips).
final class ArchiveTests: XCTestCase {
  var sandbox: Sandbox!
  var source: URL!

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    source = try sandbox.dir("src")
    try "hello".write(to: source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let nested = try sandbox.dir("dir with space/ünïcode", in: source)
    try "deep".write(
      to: nested.appendingPathComponent("b#=.txt"), atomically: true, encoding: .utf8)
    try "star".write(
      to: source.appendingPathComponent("we*ird?[x].txt"), atomically: true, encoding: .utf8)
    try sandbox.dir("empty", in: source)
    // compresses well
    try Data(repeating: 0x5A, count: 200_000).write(to: source.appendingPathComponent("big.bin"))
  }
  override func tearDown() { sandbox.tearDown() }

  // MARK: Fixture builders

  private func dittoZip(_ name: String = "fixture.zip") throws -> URL {
    let url = sandbox.root.appendingPathComponent(name)
    try runTool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", source.path, url.path])
    return url
  }

  private func tarArchive(_ name: String, flags: String) throws -> URL {
    let url = sandbox.root.appendingPathComponent(name)
    try runTool("/usr/bin/tar", [flags, url.path, "-C", source.path, "."])
    return url
  }

  private func sha256(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private func listNames(_ url: URL) throws -> [String] {
    let opened = try ArchiveIndexCache(capacity: 2).open(url)
    return opened.index.entries.map { $0.path + ($0.isDirectory ? "/" : "") }
  }

  // MARK: URL form

  func testArchiveURLRoundTripParentAndName() throws {
    let archive = URL(fileURLWithPath: "/Users/me/dir with space/ar!chive.zip")
    let root = ArchiveURL.root(of: archive)
    XCTAssertEqual(root.scheme, "archive")
    XCTAssertEqual(ArchiveURL.location(of: root), .init(archiveFile: archive, innerPath: ""))
    XCTAssertEqual(
      ArchiveURL.parent(of: root), archive.deletingLastPathComponent(),
      "Up from the root leaves the archive")

    let deep = ArchiveURL.url(archiveFile: archive, innerPath: "inner dir/ünï #=.txt")
    XCTAssertEqual(
      deep.path, "/Users/me/dir with space/ar!chive.zip!/inner dir/ünï #=.txt", "FileItem.id form")
    XCTAssertEqual(ArchiveURL.location(of: deep)?.innerPath, "inner dir/ünï #=.txt")
    XCTAssertEqual(ArchiveURL.name(of: deep), "ünï #=.txt")
    XCTAssertEqual(
      ArchiveURL.parent(of: deep), ArchiveURL.url(archiveFile: archive, innerPath: "inner dir"))
    XCTAssertEqual(
      deep.standardizedFileURL, deep,
      "the pane standardizes every URL; archive URLs must survive it")
    XCTAssertFalse(deep.isFileURL)
    XCTAssertNil(
      ArchiveURL.location(of: URL(fileURLWithPath: "/tmp/x!/y")),
      "a file URL is never an archive location")
    XCTAssertEqual(StandardLocations.parent(of: deep), ArchiveURL.parent(of: deep))
  }

  // MARK: Index safety

  func testIndexNormalizesAndRejectsHostilePaths() {
    XCTAssertEqual(ArchiveIndex.normalize("./a//b\\c/"), "a/b/c")
    XCTAssertEqual(ArchiveIndex.normalize("a/./b"), "a/b")
    XCTAssertEqual(
      ArchiveIndex.normalize("/etc/passwd"), "etc/passwd", "a full path loses its root")
    XCTAssertEqual(ArchiveIndex.normalize("\\\\host\\a"), "host/a")
    for hostile in ["../x", "/../x", "a/../../x", "/", "a\0b", "", ".", "./", "..\\x"] {
      XCTAssertNil(
        ArchiveIndex.normalize(hostile), "'\(hostile.debugDescription)' must be rejected")
    }
    let index = ArchiveIndex(rawEntries: [
      ArchiveEntry(
        path: "a/b/c.txt", isDirectory: false, size: 1, modified: nil, locator: .tar(dataOffset: 0)),
      ArchiveEntry(
        path: "../evil", isDirectory: false, size: 1, modified: nil, locator: .tar(dataOffset: 0)),
      ArchiveEntry(
        path: "a/b/c.txt", isDirectory: false, size: 9, modified: nil, locator: .tar(dataOffset: 9)),
      ArchiveEntry(
        path: "dup", isDirectory: false, size: 1, modified: nil, locator: .tar(dataOffset: 0)),
      ArchiveEntry(
        path: "dup/", isDirectory: true, size: 0, modified: nil, locator: .tar(dataOffset: 0)),
    ])
    XCTAssertEqual(index.rejectedNames, ["../evil"])
    XCTAssertEqual(
      index.list("")?.map(\.path), ["a", "dup"],
      "implied 'a' exists; the directory wins over the file 'dup'")
    XCTAssertEqual(index.list("a")?.map(\.path), ["a/b"])
    XCTAssertEqual(index.entry(at: "a/b/c.txt")?.size, 1, "the first file of a name wins")
    XCTAssertNil(index.list("missing"))
    XCTAssertNil(index.list("a/b/c.txt"), "a file is not a directory")
    XCTAssertEqual(index.subtree(of: "a").map(\.path), ["a/b", "a/b/c.txt"])
  }

  func testCraftedZipWithTraversalNamesListsOnlySafeEntries() throws {
    let zip = try sandbox.craftZip(
      "evil.zip",
      entries: [
        ("../../escape.txt", Data("x".utf8), nil, nil),
        ("/abs.txt", Data("x".utf8), nil, nil),
        ("ok/fine.txt", Data("fine".utf8), nil, nil),
      ])
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    XCTAssertEqual(opened.index.entries.map(\.path), ["abs.txt", "ok", "ok/fine.txt"])
    XCTAssertEqual(opened.index.rejectedNames, ["../../escape.txt"])
    let out = sandbox.root.appendingPathComponent("out")
    let materializer = ArchiveMaterializer(root: out)
    let urls = try materializer.materialize(opened.index.entries, from: opened, password: nil)
    XCTAssertTrue(
      urls.allSatisfy { FSIdentity.path($0.path, isInside: out.path) },
      "nothing lands outside the extraction root")
    XCTAssertEqual(try String(contentsOf: urls[2], encoding: .utf8), "fine")
  }

  func testDeclaredSizeLiesAndBadCRCAreRefused() throws {
    let tooSmall = try sandbox.craftZip(
      "small.zip", entries: [("f.txt", Data("twelve bytes".utf8), 5, nil)])
    let opened = try ArchiveIndexCache(capacity: 1).open(tooSmall)
    let entry = try XCTUnwrap(opened.index.entry(at: "f.txt"))
    XCTAssertThrowsError(
      try opened.reader.extract(
        entry, to: sandbox.root.appendingPathComponent("o1"), password: nil, progress: { _ in })
    ) {
      guard case ArchiveReadError.integrity? = $0 as? ArchiveReadError else {
        return XCTFail("\($0)")
      }
    }
    let badCRC = try sandbox.craftZip(
      "crc.zip", entries: [("f.txt", Data("data".utf8), nil, 0xDEAD_BEEF)])
    let opened2 = try ArchiveIndexCache(capacity: 1).open(badCRC)
    let entry2 = try XCTUnwrap(opened2.index.entry(at: "f.txt"))
    XCTAssertThrowsError(
      try opened2.reader.extract(
        entry2, to: sandbox.root.appendingPathComponent("o2"), password: nil, progress: { _ in })
    ) {
      guard case ArchiveReadError.integrity? = $0 as? ArchiveReadError else {
        return XCTFail("\($0)")
      }
    }
  }

  func testTruncatedAndNonArchiveFilesFailCleanly() throws {
    let zip = try dittoZip()
    let data = try Data(contentsOf: zip)
    let truncated = sandbox.root.appendingPathComponent("trunc.zip")
    try data.prefix(data.count / 2).write(to: truncated)
    XCTAssertThrowsError(try ArchiveIndexCache(capacity: 1).open(truncated))
    let text = try sandbox.file("plain.zip", bytes: 40)
    XCTAssertThrowsError(
      try ArchiveIndexCache(capacity: 1).open(text), "40 bytes of 'A' are not a zip")
    XCTAssertThrowsError(
      try ArchiveIndexCache(capacity: 1).open(sandbox.root), "a folder is not an archive")
  }

  // MARK: zip

  func testDittoZipListsTreeWithImpliedDirectoriesAndUnicode() throws {
    let zip = try dittoZip()
    let names = try listNames(zip)
    XCTAssertTrue(names.contains("a.txt"))
    XCTAssertTrue(names.contains("dir with space/"))
    XCTAssertTrue(names.contains("dir with space/ünïcode/b#=.txt"))
    XCTAssertTrue(names.contains("empty/"))
    XCTAssertTrue(names.contains("we*ird?[x].txt"))
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    XCTAssertEqual(opened.format, .zip)
    XCTAssertEqual(opened.index.entry(at: "big.bin")?.size, 200_000)
    guard
      case .zip(_, let method, _, _, let compressed, _)? = opened.index.entry(at: "big.bin")?
        .locator
    else { return XCTFail() }
    XCTAssertEqual(method, 8, "ditto deflates")
    XCTAssertLessThan(compressed, 10_000)
  }

  func testZipExtractionMatchesOriginalsForStoredAndDeflated() throws {
    let stored = sandbox.root.appendingPathComponent("stored.zip")
    try runTool("/usr/bin/zip", ["-q", "-0", "-r", stored.path, "."], cwd: source)
    for zip in [try dittoZip(), stored] {
      let opened = try ArchiveIndexCache(capacity: 1).open(zip)
      let out = sandbox.root.appendingPathComponent("out-\(zip.lastPathComponent)")
      let materializer = ArchiveMaterializer(root: out)
      for name in ["a.txt", "big.bin", "dir with space/ünïcode/b#=.txt", "we*ird?[x].txt"] {
        let entry = try XCTUnwrap(opened.index.entry(at: name), name)
        let local = try materializer.materialize([entry], from: opened, password: nil)[0]
        XCTAssertEqual(
          try sha256(local), try sha256(source.appendingPathComponent(name)),
          "\(zip.lastPathComponent): \(name)")
      }
    }
  }

  /// ZipCrypto checks a password against one header byte, so about one wrong
  /// password in 256 gets past it. Such a password must still be reported as
  /// wrong — not as damage, and without leaving a garbage file of the right
  /// size behind (the materializer would take it for an extracted entry).
  func testAWrongZipCryptoPasswordThatPassesTheHeaderCheckIsStillWrong() throws {
    // Small on purpose: ZipCrypto decrypts byte by byte, slow in a Debug build.
    let small = source.appendingPathComponent("small.bin")
    try Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 % 7) }).write(to: small)
    for (name, level) in [("stored.zip", "-0"), ("deflated.zip", "-6")] {
      let zip = sandbox.root.appendingPathComponent(name)
      try runTool("/usr/bin/zip", ["-q", level, "-P", "pw", zip.path, "small.bin"], cwd: source)
      let opened = try ArchiveIndexCache(capacity: 1).open(zip)
      let entry = try XCTUnwrap(opened.index.entry(at: "small.bin"))
      let colliding = try passwordPassingTheHeaderCheck(of: entry, in: zip)
      let out = sandbox.root.appendingPathComponent("out-\(name)")
      XCTAssertThrowsError(
        try opened.reader.extract(entry, to: out, password: colliding, progress: { _ in })
      ) {
        XCTAssertEqual($0 as? ArchiveReadError, .wrongPassword, name)
      }
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: out.path), "no partial file left: \(name)")
      try opened.reader.extract(entry, to: out, password: "pw", progress: { _ in })
      XCTAssertEqual(try sha256(out), try sha256(small), name)
    }
  }

  /// Searches deterministically for a wrong password whose decrypted header
  /// byte matches the entry's check byte (one in 256 on average).
  private func passwordPassingTheHeaderCheck(of entry: ArchiveEntry, in zip: URL) throws -> String {
    guard case .zip(let headerOffset, _, let flags, let crc, _, let dosTime) = entry.locator else {
      throw ArchiveReadError.corrupt("not a zip entry")
    }
    let handle = try FileHandle(forReadingFrom: zip)
    defer { try? handle.close() }
    let fileSize = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? UInt64)
    try handle.seek(
      toOffset: try ZipReader.dataOffset(
        handle, localHeaderOffset: headerOffset, fileSize: fileSize))
    let header = try XCTUnwrap(handle.read(upToCount: 12))
    let check = ZipReader.zipCryptoCheckByte(flags: flags, crc: crc, dosTime: dosTime)
    for index in 0..<100_000 {
      let candidate = "wrong\(index)"
      var decryptor = ZipCryptoDecryptor(password: candidate)
      if decryptor.decrypt(header)[11] == check { return candidate }
    }
    // fails the test, never skips it
    throw ArchiveReadError.corrupt("no colliding password among 100 000 candidates")
  }

  /// The authentication code says nothing about the decrypted bytes.
  func testADecryptionThatFailsIsAnError() throws {
    XCTAssertEqual(
      try ZipAESDecryptor.keystreamBlock(key: Data(count: 16), counter: 1).count, 16)
    XCTAssertThrowsError(try ZipAESDecryptor.keystreamBlock(key: Data(count: 5), counter: 1))
  }

  func testZipPasswordsZipCryptoAndAES() throws {
    let traditional = sandbox.root.appendingPathComponent("zc.zip")
    try runTool(
      "/usr/bin/zip", ["-q", "-P", "pw", "-r", traditional.path, "a.txt", "big.bin"], cwd: source)
    let aes = sandbox.root.appendingPathComponent("aes.zip")
    try runTool(
      "/usr/bin/tar",
      [
        "--format=zip", "--options", "zip:encryption=aes256", "--passphrase", "pw",
        "-cf", aes.path, "-C", source.path, "a.txt", "big.bin",
      ])
    for zip in [traditional, aes] {
      let opened = try ArchiveIndexCache(capacity: 1).open(zip)
      XCTAssertTrue(opened.index.hasEncryptedEntries, zip.lastPathComponent)
      XCTAssertEqual(
        opened.index.list("")?.map(\.path), ["a.txt", "big.bin"], "listing needs no password")
      let big = try XCTUnwrap(opened.index.entry(at: "big.bin"))
      let out = sandbox.root.appendingPathComponent("o-\(zip.lastPathComponent)")
      XCTAssertThrowsError(
        try opened.reader.extract(big, to: out, password: nil, progress: { _ in })
      ) {
        XCTAssertEqual($0 as? ArchiveReadError, .passwordRequired, zip.lastPathComponent)
      }
      XCTAssertThrowsError(
        try opened.reader.extract(big, to: out, password: "nope", progress: { _ in })
      ) {
        XCTAssertEqual($0 as? ArchiveReadError, .wrongPassword, zip.lastPathComponent)
      }
      try opened.reader.extract(big, to: out, password: "pw", progress: { _ in })
      XCTAssertEqual(
        try sha256(out), try sha256(source.appendingPathComponent("big.bin")), zip.lastPathComponent
      )
      let small = try XCTUnwrap(opened.index.entry(at: "a.txt"))
      let out2 = sandbox.root.appendingPathComponent("o2-\(zip.lastPathComponent)")
      try opened.reader.extract(small, to: out2, password: "pw", progress: { _ in })
      XCTAssertEqual(try String(contentsOf: out2, encoding: .utf8), "hello")
    }
  }

  // MARK: tar family

  func testTarGzipAndXzListAndExtractInOnePass() throws {
    let longName = String(repeating: "long-", count: 30) + "name.txt"  // > 100 chars → pax header
    try "pax".write(to: source.appendingPathComponent(longName), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(
      at: source.appendingPathComponent("link"),
      withDestinationURL: source.appendingPathComponent("a.txt"))
    for (name, flags, format) in [
      ("x.tar", "-cf", ArchiveFormat.tar), ("x.tgz", "-czf", .tarGzip), ("x.txz", "-cJf", .tarXz),
    ] {
      let archive = try tarArchive(name, flags: flags)
      let opened = try ArchiveIndexCache(capacity: 1).open(archive)
      XCTAssertEqual(opened.format, format, name)
      let names = opened.index.entries.map(\.path)
      XCTAssertTrue(names.contains("a.txt"), "\(name): './' prefixes are stripped")
      XCTAssertTrue(names.contains(longName), "\(name): pax long name")
      XCTAssertTrue(names.contains("dir with space/ünïcode/b#=.txt"), name)
      XCTAssertFalse(
        opened.index.entry(at: "link")?.isExtractable ?? false,
        "\(name): symlinks are listed but never extracted: \(String(describing: opened.index.entry(at: "link")))"
      )
      let out = sandbox.root.appendingPathComponent("out-\(name)")
      let wanted = ["big.bin", "a.txt", longName].compactMap { opened.index.entry(at: $0) }
      let locals = try ArchiveMaterializer(root: out).materialize(
        wanted, from: opened, password: nil)
      for (entry, local) in zip(wanted, locals) {
        XCTAssertEqual(
          try sha256(local), try sha256(source.appendingPathComponent(entry.path)),
          "\(name): \(entry.path)")
      }
    }
  }

  // MARK: tool backend (bsdtar)

  func testSevenZipAndBzip2ThroughSystemTarWithAwkwardNames() throws {
    let sevenZip = sandbox.root.appendingPathComponent("x.7z")
    try runTool("/usr/bin/tar", ["--format=7zip", "-cf", sevenZip.path, "-C", source.path, "."])
    let bzip2 = try tarArchive("x.tbz2", flags: "-cjf")
    for (archive, format) in [(sevenZip, ArchiveFormat.sevenZip), (bzip2, .tarBzip2)] {
      let opened = try ArchiveIndexCache(capacity: 1).open(archive)
      XCTAssertEqual(opened.format, format)
      let names = opened.index.entries.map(\.path)
      XCTAssertTrue(
        names.contains("dir with space/ünïcode/b#=.txt"),
        "\(archive.lastPathComponent): octal escapes decoded")
      XCTAssertTrue(names.contains("we*ird?[x].txt"))
      XCTAssertTrue(names.contains("empty"))
      let out = sandbox.root.appendingPathComponent("out-\(archive.lastPathComponent)")
      for name in ["we*ird?[x].txt", "dir with space/ünïcode/b#=.txt", "big.bin"] {
        let entry = try XCTUnwrap(opened.index.entry(at: name), name)
        let local = try ArchiveMaterializer(root: out).materialize(
          [entry], from: opened, password: nil)[0]
        XCTAssertEqual(
          try sha256(local), try sha256(source.appendingPathComponent(name)),
          "\(archive.lastPathComponent): \(name)")
      }
    }
    XCTAssertEqual(ProcessArchiveReader.unescapeMtree("a\\040b\\134c"), "a b\\c")
    XCTAssertEqual(ProcessArchiveReader.escapingGlob("we*ird?[x]\\y"), "we\\*ird\\?\\[x]\\\\y")
  }

  func testADamagedSevenZipLeavesNoPartialFileBehind() throws {
    let good = sandbox.root.appendingPathComponent("good.7z")
    try runTool("/usr/bin/tar", ["--format=7zip", "-cf", good.path, "-C", source.path, "big.bin"])
    var bytes = try Data(contentsOf: good)
    let middle = bytes.count / 2
    // the packed data, not the trailing header
    for offset in middle..<(middle + 16) { bytes[offset] ^= 0xFF }
    let damaged = sandbox.root.appendingPathComponent("damaged.7z")
    try bytes.write(to: damaged)
    let out = sandbox.root.appendingPathComponent("out/big.bin")
    do {
      let opened = try ArchiveIndexCache(capacity: 1).open(damaged)
      let entry = try XCTUnwrap(opened.index.entry(at: "big.bin"))
      XCTAssertThrowsError(
        try opened.reader.extract(entry, to: out, password: nil, progress: { _ in }),
        "damaged data is an error")
    } catch {
      // The damage reached the header: refusing to open is the other correct outcome.
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: out.path),
      "whatever the tool wrote before failing is removed")
  }

  func testEncryptedArchiveThroughToolBackendIsReported() throws {
    // Only 7z/rar reach the tool backend. No tool here creates an encrypted
    // 7z; an AES zip stands in for the stderr classification. bsdtar re-asks
    // for a passphrase for ~8 s unless stopped at the first prompt, so the
    // time is part of the check.
    let aes = sandbox.root.appendingPathComponent("aes.zip")
    try runTool(
      "/usr/bin/tar",
      [
        "--format=zip", "--options", "zip:encryption=aes256", "--passphrase", "pw",
        "-cf", aes.path, "-C", source.path, "a.txt",
      ])
    let reader = try ProcessArchiveReader(fileURL: aes)
    let started = Date()
    XCTAssertThrowsError(try reader.readEntries()) {
      XCTAssertEqual($0 as? ArchiveReadError, .encryptedUnsupported)
    }
    XCTAssertLessThan(
      Date().timeIntervalSince(started), 2, "fails at once instead of re-asking for a passphrase")
  }

  // MARK: Provider

  func testProviderListsMaterializesAndRefusesMutations() async throws {
    let zip = try dittoZip()
    let provider = ArchiveProvider(
      cache: ArchiveIndexCache(capacity: 2), passwords: ArchivePasswords(),
      materializer: ArchiveMaterializer(root: sandbox.root.appendingPathComponent("mat")))
    let root = ArchiveURL.root(of: zip)
    let items = try await provider.list(root, includeHidden: false)
    XCTAssertEqual(
      items.map(\.name).sorted(), ["a.txt", "big.bin", "dir with space", "empty", "we*ird?[x].txt"])
    let withHidden = try await provider.list(root, includeHidden: true)
    XCTAssertTrue(
      withHidden.contains { $0.name == "__MACOSX" },
      "ditto's resource-fork folder is hidden, not dropped")
    let dir = try XCTUnwrap(items.first { $0.name == "dir with space" })
    XCTAssertTrue(
      dir.isDirectory && dir.isNavigable == true, "entries inside are plain folders for the UI")
    XCTAssertEqual(dir.url, ArchiveURL.url(archiveFile: zip, innerPath: "dir with space"))
    XCTAssertEqual(dir.id, zip.path + "!/dir with space")
    let inner = try await provider.list(dir.url, includeHidden: false)
    XCTAssertEqual(inner.map(\.name), ["ünïcode"])
    let text = try XCTUnwrap(items.first { $0.name == "a.txt" })
    XCTAssertEqual(text.contentTypeIdentifier, "public.plain-text")
    XCTAssertEqual(text.size, 5)

    let local = try await provider.localCopy(text.url).url
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "hello")
    let whole = try await provider.materialize([dir.url])
    XCTAssertEqual(
      try sha256(whole[0].appendingPathComponent("ünïcode/b#=.txt")),
      try sha256(source.appendingPathComponent("dir with space/ünïcode/b#=.txt")))
    let size = try await provider.extractionNeed(of: [root]).bytes
    let opened = try await provider.open(zip)
    XCTAssertEqual(
      size, opened.index.totalSize, "everything that would be extracted, resource forks included")
    XCTAssertGreaterThanOrEqual(size, 200_000 + 5 + 4 + 4)

    do {
      _ = try await provider.list(
        ArchiveURL.url(archiveFile: zip, innerPath: "nope"), includeHidden: false)
      XCTFail()
    } catch { XCTAssertEqual((error as NSError).code, CocoaError.fileReadNoSuchFile.rawValue) }
    do {
      _ = try await provider.createFolder(in: root, name: "x")
      XCTFail()
    } catch {
      guard case FileSystemError.unsupported? = error as? FileSystemError else {
        return XCTFail("\(error)")
      }
    }
    do {
      _ = try await provider.trash([text.url])
      XCTFail()
    } catch {
      guard case FileSystemError.unsupported? = error as? FileSystemError else {
        return XCTFail("\(error)")
      }
    }
  }

  func testProviderAsksForAPasswordOnceAndRemembersIt() async throws {
    let zip = sandbox.root.appendingPathComponent("zc.zip")
    try runTool("/usr/bin/zip", ["-q", "-P", "pw", "-r", zip.path, "a.txt"], cwd: source)
    let provider = ArchiveProvider(
      cache: ArchiveIndexCache(capacity: 2), passwords: ArchivePasswords(),
      materializer: ArchiveMaterializer(root: sandbox.root.appendingPathComponent("mat")))
    let url = ArchiveURL.url(archiveFile: zip, innerPath: "a.txt")
    do {
      _ = try await provider.localCopy(url)
      XCTFail("needs a password")
    } catch { XCTAssertEqual(error as? FileSystemError, .passwordRequired(path: zip.path)) }
    provider.setPassword("pw", for: zip)
    let local = try await provider.localCopy(url).url
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "hello")
  }

  func testFileItemFlagsAndFormatDetection() throws {
    let zip = makeItem("x.zip", type: "public.zip-archive")
    XCTAssertTrue(zip.isArchive && zip.canEnter && !zip.isNavigable)
    XCTAssertTrue(makeItem("x.tar.gz").isArchive)
    XCTAssertTrue(makeItem("x.7z").isArchive)
    XCTAssertFalse(makeItem("notes.gz").isArchive, "a lone gzip file is not a folder")
    XCTAssertFalse(
      makeItem("photo.zip", isDirectory: true).isArchive, "a folder named .zip is a folder")
    XCTAssertFalse(
      makeItem("x.zip", isDirectory: false, type: "public.folder").isArchive, "the UTI disagrees")
    XCTAssertTrue(makeItem("Docs", isDirectory: true).canEnter)
    XCTAssertFalse(makeItem("App.app", isDirectory: true, isPackage: true).canEnter)
    XCTAssertEqual(try ArchiveFormat.detect(fileURL: try dittoZip()), .zip)
    XCTAssertEqual(try ArchiveFormat.detect(fileURL: try tarArchive("t.tar", flags: "-cf")), .tar)
    XCTAssertEqual(ArchiveFormat.detect(head: Data([0x1F, 0x8B, 0x08])), .tarGzip)
    XCTAssertEqual(ArchiveFormat.detect(head: Data("hello".utf8)), nil)
  }

  // MARK: Search

  func testSearchInsideAnArchiveAndOptInSearchIntoArchives() throws {
    let zip = try dittoZip()
    let cache = ArchiveIndexCache(capacity: 2)
    let inside = try SearchEngine.archiveMatches(
      query: SearchQuery(text: "*.txt"), root: ArchiveURL.root(of: zip),
      includeHidden: false, cache: cache)
    XCTAssertEqual(
      inside.map(\.name).sorted(), ["a.txt", "b#=.txt", "we*ird?[x].txt"],
      "deep search filters the whole index")
    XCTAssertTrue(inside.allSatisfy { ArchiveURL.isArchiveURL($0.url) })
    let shallow = try SearchEngine.archiveMatches(
      query: SearchQuery(text: "txt", deep: false),
      root: ArchiveURL.url(archiveFile: zip, innerPath: "dir with space"),
      includeHidden: false, cache: cache)
    XCTAssertTrue(shallow.isEmpty, "shallow = direct children only")
    XCTAssertThrowsError(
      try SearchEngine.archiveMatches(
        query: SearchQuery(text: "x", field: .contents),
        root: ArchiveURL.root(of: zip), includeHidden: false, cache: cache),
      "Contents search is not available inside archives")

    var found: [String] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "b#=", includeArchives: false), root: sandbox.root,
      includeHidden: false,
      batchSize: 50, emit: { found += $0.map(\.url.path) })
    XCTAssertEqual(found.count, 1, "without the option only the real file is found")
    found = []
    try SearchEngine.walk(
      query: SearchQuery(text: "b#=", includeArchives: true), root: sandbox.root,
      includeHidden: false,
      batchSize: 50, emit: { found += $0.map(\.url.path) })
    XCTAssertEqual(found.count, 2, "with the option the copy inside fixture.zip is found too")
    XCTAssertTrue(found.contains { $0.contains("fixture.zip!/") })
  }

  func testMaterializerPurgeRemovesOnlyOldFolders() throws {
    let root = try sandbox.dir("mat")
    let old = try sandbox.dir("old", in: root)
    let fresh = try sandbox.dir("fresh", in: root)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -3 * 24 * 3600)], ofItemAtPath: old.path)
    ArchiveMaterializer(root: root).purge()
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
  }

  /// A folder's own date moves only when an entry right inside it changes: a
  /// file saved deep inside an old extraction, or an edit kept in an old
  /// `Edited` folder an hour ago, keeps the folder. Once all of it is old, a
  /// file extraction did not write still stays.
  func testPurgeKeepsAFileItDidNotExtractDeepInside() throws {
    let root = try sandbox.dir("mat")
    let old = try sandbox.dir("old", in: root)
    let deep = try sandbox.dir("a/b", in: old)
    let recent = try sandbox.file("kept.txt", in: deep)
    let threeDays = Date(timeIntervalSinceNow: -3 * 24 * 3600)
    for url in [old, old.appendingPathComponent("a"), deep] {
      try FileManager.default.setAttributes([.modificationDate: threeDays], ofItemAtPath: url.path)
    }
    ArchiveMaterializer(root: root).purge()
    XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))

    try FileManager.default.setAttributes(
      [.modificationDate: threeDays], ofItemAtPath: recent.path)
    ArchiveMaterializer(root: root).purge()
    XCTAssertTrue(sandbox.exists(recent))
    let trashed = (try? FileManager.default.contentsOfDirectory(atPath: sandbox.trash.path)) ?? []
    XCTAssertEqual(trashed, [], "and nothing goes to the Trash")
  }

  // MARK: Hardening (G3)

  func testAnArchiveInsideAFolderNamedWithABangResolves() throws {
    let archive = URL(fileURLWithPath: "/Users/me/Important!/a.zip")
    let inner = ArchiveURL.url(archiveFile: archive, innerPath: "docs/x!.txt")
    let location = try XCTUnwrap(ArchiveURL.location(of: inner))
    XCTAssertEqual(location.archiveFile.path, "/Users/me/Important!/a.zip")
    XCTAssertEqual(location.innerPath, "docs/x!.txt")
    XCTAssertEqual(inner.path, "/Users/me/Important!/a.zip!/docs/x!.txt", "FileItem.id form")
    let root = ArchiveURL.url(archiveFile: archive, innerPath: "")
    XCTAssertTrue(try XCTUnwrap(ArchiveURL.location(of: root)).isRoot)
    XCTAssertEqual(ArchiveURL.parent(of: inner)?.path, "/Users/me/Important!/a.zip!/docs")
  }

  func testZipSymlinksAreListedButNeverExtractedAsFiles() throws {
    try FileManager.default.createSymbolicLink(
      at: source.appendingPathComponent("link"),
      withDestinationURL: source.appendingPathComponent("a.txt"))
    let zip = sandbox.root.appendingPathComponent("links.zip")
    try runTool("/usr/bin/zip", ["-q", "-y", "-r", zip.path, "."], cwd: source)
    let opened = try ArchiveIndexCache(capacity: 1).open(zip)
    let link = try XCTUnwrap(opened.index.entry(at: "link"))
    XCTAssertFalse(link.isExtractable, "its bytes are the target path, not a file")
    XCTAssertTrue(try XCTUnwrap(opened.index.entry(at: "a.txt")).isExtractable)
    XCTAssertEqual(
      ZipReader.unixMode(versionMadeBy: 3 << 8, externalAttributes: 0o120777 << 16), 0o120000)
    XCTAssertNil(
      ZipReader.unixMode(versionMadeBy: 0, externalAttributes: 0o120777 << 16),
      "a DOS host keeps no mode in the attributes")
  }

  func testZipCryptoCheckByteComesFromTheRawDOSTime() {
    XCTAssertEqual(
      ZipReader.zipCryptoCheckByte(flags: 0x0008, crc: 0xDEAD_BEEF, dosTime: 0xABCD), 0xAB)
    XCTAssertEqual(ZipReader.zipCryptoCheckByte(flags: 0, crc: 0xDEAD_BEEF, dosTime: 0xABCD), 0xDE)
  }

  func testEntriesThatWouldShareAFileOnDiskAreRefused() throws {
    func entry(_ path: String) -> ArchiveEntry {
      ArchiveEntry(
        path: path, isDirectory: false, size: 1, modified: nil, locator: .tar(dataOffset: 0))
    }
    XCTAssertThrowsError(
      try ArchiveMaterializer.checkNamesAreDistinctOnDisk([entry("a.txt"), entry("A.txt")]))
    XCTAssertThrowsError(
      try ArchiveMaterializer.checkNamesAreDistinctOnDisk([
        entry("d/Straße.txt"), entry("D/Strasse.txt"),
      ]))
    XCTAssertThrowsError(
      try ArchiveMaterializer.checkNamesAreDistinctOnDisk([entry("ﬁle.txt"), entry("file.txt")]))
    XCTAssertNoThrow(
      try ArchiveMaterializer.checkNamesAreDistinctOnDisk([entry("a.txt"), entry("b/a.txt")]))
  }

  /// One name on the disk cannot be a file and a folder: the file would
  /// take the place of the folder and of all that was extracted into it.
  func testAFileNamedAsAFolderIsRefused() throws {
    func entry(_ path: String, folder: Bool = false) -> ArchiveEntry {
      ArchiveEntry(
        path: path, isDirectory: folder, size: 1, modified: nil, locator: .tar(dataOffset: 0))
    }
    let check = ArchiveMaterializer.checkNamesAreDistinctOnDisk
    XCTAssertThrowsError(try check([entry("Docs/guide.txt"), entry("docs")], []))
    XCTAssertThrowsError(try check([entry("docs"), entry("docs/guide.txt")], []), "the same case")
    XCTAssertThrowsError(
      try check([entry("a/B/c/d.txt"), entry("A/b")], []), "a folder in the middle")
    XCTAssertThrowsError(
      try check([entry("docs")], [entry("Docs", folder: true)]), "a folder the archive lists, empty"
    )
    XCTAssertThrowsError(
      try check([entry("top")], [entry("Top/inner", folder: true)]), "the parent of a listed folder"
    )
    XCTAssertNoThrow(
      try check([entry("Docs/a.txt"), entry("docs/b.txt"), entry("docs.txt")], []),
      "two spellings of one folder only share the folder")
    XCTAssertNoThrow(try check([entry("a/docs"), entry("b/Docs/x.txt")], []), "other parents")
  }

  func testMtreeSizesAndTimesAreTheToolsClaim() {
    let listing = Data(
      """
      ./bad time=1.5 type=file size=-5
      ./nan time=nan type=file size=3
      ./dir time=inf type=dir size=0
      ./ok time=1700000000.0 type=file size=7
      """.utf8)
    let entries = ProcessArchiveReader.parseMtree(listing)
    XCTAssertEqual(entries.map(\.path), ["./nan", "./dir", "./ok"], "a negative size is no entry")
    XCTAssertNil(entries[0].modified)
    XCTAssertNil(entries[1].modified)
    XCTAssertNotNil(entries[2].modified)
  }

  // MARK: Quick listing

  /// A big archive is listed without its data: the same names and sizes, and
  /// dates to the minute or the day.
  func testTheQuickListingNamesWhatTheExactOneDoes() throws {
    let tree = sandbox.root.appendingPathComponent("names", isDirectory: true)
    let inner = tree.appendingPathComponent("sub dir", isDirectory: true)
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    let names = [
      "plain.txt", "a -> b", "a link to b", "back\\slash", "new\nline", "tab\tname", " around ",
      "кирилл é.txt", "we*ird?[x]",
    ]
    for (index, name) in names.enumerated() {
      try Data(repeating: 65, count: index + 1).write(to: inner.appendingPathComponent(name))
    }
    let old = inner.appendingPathComponent("old.txt")
    try Data("old".utf8).write(to: old)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: old.path)
    try FileManager.default.createSymbolicLink(
      at: inner.appendingPathComponent("link"), withDestinationURL: old)
    try FileManager.default.linkItem(at: old, to: inner.appendingPathComponent("second name"))
    for format in ["7zip", "cpio", "xar", "iso9660"] {
      let archive = sandbox.root.appendingPathComponent("names.\(format)")
      try runTool("/usr/bin/tar", ["--format", format, "-cf", archive.path, "."], cwd: tree)
      let reader = try ProcessArchiveReader(fileURL: archive)
      let exact = ArchiveIndex(rawEntries: try reader.readEntries()).entries
      let quick = ArchiveIndex(rawEntries: try reader.readTable()).entries
      XCTAssertEqual(Set(quick.map(\.path)), Set(exact.map(\.path)), format)
      for entry in exact {
        let same = try XCTUnwrap(quick.first { $0.path == entry.path }, "\(format) \(entry.path)")
        XCTAssertEqual(same.isDirectory, entry.isDirectory, "\(format) \(entry.path)")
        XCTAssertEqual(same.size, entry.size, "\(format) \(entry.path)")
        XCTAssertEqual(same.special, entry.special, "\(format) \(entry.path)")
        guard let exactDate = entry.modified else { continue }  // a folder the format left out
        let quickDate = try XCTUnwrap(same.modified, "\(format) \(entry.path)")
        let off = abs(quickDate.timeIntervalSince(exactDate))
        let isOld = exactDate < Date(timeIntervalSince1970: 1_100_000_000)
        XCTAssertLessThan(off, isOld ? 86_400 : 60, "\(format) \(entry.path)")
      }
    }
  }

  func testAnArchiveTooBigForTheExactListingOpensWithTheQuickOne() throws {
    let tree = sandbox.root.appendingPathComponent("quick", isDirectory: true)
    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
    try Data("12345".utf8).write(to: tree.appendingPathComponent("a.txt"))
    let archive = sandbox.root.appendingPathComponent("quick.7z")
    try runTool("/usr/bin/tar", ["--format", "7zip", "-cf", archive.path, "a.txt"], cwd: tree)
    var reader = try ProcessArchiveReader(fileURL: archive, format: .sevenZip)
    reader.exactListingBudget = 0  // every archive is too big for this
    let entries = try reader.readEntries()
    XCTAssertEqual(entries.map(\.path), ["a.txt"])
    let out = sandbox.root.appendingPathComponent("out.txt")
    try reader.extract(try XCTUnwrap(entries.first), to: out, password: nil, progress: { _ in })
    XCTAssertEqual(try Data(contentsOf: out), Data("12345".utf8))
  }

  /// An archive that is saved into is compared with its listing: one way only.
  func testACompressedTarIsAlwaysListedExactly() throws {
    let file = sandbox.root.appendingPathComponent("any")
    XCTAssertNil(try ProcessArchiveReader(fileURL: file, format: .tarBzip2).exactListingBudget)
    XCTAssertNotNil(try ProcessArchiveReader(fileURL: file, format: .rar).exactListingBudget)
  }

  func testTableDatesTakeTheNearestYear() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date? {
      calendar.date(
        from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
    }
    let now = try XCTUnwrap(at(2027, 1, 10))
    func date(_ month: String, _ day: String, _ rest: String) -> Date? {
      ProcessArchiveReader.date(
        month: month, day: day, yearOrTime: rest, now: now, calendar: calendar)
    }
    XCTAssertEqual(date("Dec", "29", "23:15"), at(2026, 12, 29, 23, 15), "last year's December")
    XCTAssertEqual(date("Jan", "9", "01:02"), at(2027, 1, 9, 1, 2))
    XCTAssertEqual(date("Jul", "1", "2021"), at(2021, 7, 1))
    XCTAssertNil(date("Foo", "1", "2021"))
    XCTAssertNil(date("Jul", "1", "x:y"))
  }

  /// The table is the tool's word about a hostile file: what does not read as
  /// a file or a folder is no entry.
  func testATableThatDoesNotAddUpGivesNoFiles() {
    let names = Data("a\nb\nc\n".utf8)
    let table = Data(
      """
      -rw-r--r--  0 0      0          -5 Jul  1  2021 a
      crw-r--r--  0 0      0         1,2 Jul  1  2021 b
      -rw-r--r--

      """.utf8)
    let entries = ProcessArchiveReader.parseTable(table, names: names, now: Date())
    XCTAssertEqual(entries.map(\.path), ["b"], "a device is listed, a broken line is not")
    XCTAssertEqual(entries.first?.special, .device)
    XCTAssertEqual(
      ProcessArchiveReader.parseTable(table, names: Data("a\n".utf8), now: Date()).count, 0)
  }

  // MARK: Batch extraction (G5, 2.2 #15)

  /// A folder from a solid 7z extracts in one pass: hundreds of files in
  /// seconds, not one `tar` run (and one decompression) per file.
  func testAFolderFromA7zExtractsInOnePass() throws {
    let tree = sandbox.root.appendingPathComponent("tree", isDirectory: true)
    for index in 0..<300 {
      let folder = tree.appendingPathComponent("d\(index % 6)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("file \(index) ".utf8 + Data(repeating: UInt8(index % 251), count: 4_000)).write(
        to: folder.appendingPathComponent("f\(index).txt"))
    }
    let archive = sandbox.root.appendingPathComponent("tree.7z")
    try runTool("/usr/bin/tar", ["--format", "7zip", "-cf", archive.path, "."], cwd: tree)
    let opened = try ArchiveIndexCache(capacity: 1).open(archive)
    XCTAssertTrue(opened.reader is ProcessArchiveReader, "7z goes through the tool")
    let out = sandbox.root.appendingPathComponent("out", isDirectory: true)
    let started = Date()
    let urls = try ArchiveMaterializer(root: out).materialize(
      opened.index.entries, from: opened, password: nil)
    XCTAssertLessThan(Date().timeIntervalSince(started), 20, "one pass, not 300")
    let sample = try XCTUnwrap(urls.first { $0.lastPathComponent == "f123.txt" })
    XCTAssertEqual(
      try Data(contentsOf: sample),
      try Data(contentsOf: tree.appendingPathComponent("d3/f123.txt")))
    let files = urls.filter { !$0.hasDirectoryPath }
    XCTAssertEqual(files.count, 300)
    XCTAssertTrue(files.allSatisfy { FSIdentity.path($0.path, isInside: out.path) })
  }

  /// A batch still checks what tar left: a size that differs from the
  /// listing is refused, as for a streamed entry.
  func testABatchRefusesAFileOfTheWrongSize() throws {
    let tree = sandbox.root.appendingPathComponent("small", isDirectory: true)
    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
    try Data("12345".utf8).write(to: tree.appendingPathComponent("a.txt"))
    try Data("6789".utf8).write(to: tree.appendingPathComponent("b.txt"))
    let archive = sandbox.root.appendingPathComponent("small.7z")
    try runTool("/usr/bin/tar", ["--format", "7zip", "-cf", archive.path, "."], cwd: tree)
    let reader = try ProcessArchiveReader(fileURL: archive)
    let lying = try reader.readEntries().filter { !$0.isDirectory }.map { entry in
      ArchiveEntry(
        path: entry.path, isDirectory: false, size: entry.size + 1, modified: nil,
        locator: entry.locator)
    }
    let out = sandbox.root.appendingPathComponent("out", isDirectory: true)
    XCTAssertThrowsError(
      try reader.extract(
        lying, password: nil, destination: { out.appendingPathComponent($0.path) },
        progress: { _ in })
    ) { error in
      guard case .integrity? = error as? ArchiveReadError else { return XCTFail("\(error)") }
    }
  }

  func testArchiveFormatNamesComeFromTheFileName() {
    let cases = [
      "a.zip": "ZIP", "b.tar.gz": "TAR.GZ", "c.tgz": "TAR.GZ", "d.txz": "TAR.XZ",
      "e.tbz2": "TAR.BZ2",
      "f.7z": "7-Zip", "g.rar": "RAR", "h.iso": "ISO", "i.jar": "JAR", "j.cpio": "CPIO",
      "k.TAR": "TAR",
    ]
    for (name, expected) in cases {
      XCTAssertEqual(ArchiveFormat.displayName(forName: name), expected, name)
    }
  }
}
