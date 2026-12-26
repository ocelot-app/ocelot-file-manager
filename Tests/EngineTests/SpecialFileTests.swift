import XCTest

/// A named pipe read as a file waits for a writer for ever; a socket and a
/// device cannot be read at all. No operation opens one: a copy leaves it
/// out and says so, Compress and an upload of the item itself refuse.
final class SpecialFileTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  private var fm: FileManager { FileManager.default }

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  @discardableResult
  private func pipe(_ name: String, in folder: URL) throws -> URL {
    let url = folder.appendingPathComponent(name)
    guard mkfifo(url.path, 0o644) == 0 else { throw POSIXError(.EIO) }
    return url
  }

  /// `Album` with one file and one pipe.
  private func album() throws -> URL {
    let album = try sandbox.dir("Album", in: try sandbox.dir("from"))
    try Data("a".utf8).write(to: album.appendingPathComponent("a.txt"))
    try pipe("pipe", in: album)
    return album
  }

  private func isPipe(_ url: URL) -> Bool {
    var status = stat()
    return lstat(url.path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFIFO
  }

  func testEveryKindWithoutBytesIsSpecialAndFilesFoldersAndLinksAreNot() throws {
    for mode in [S_IFIFO, S_IFSOCK, S_IFCHR, S_IFBLK] {
      XCTAssertTrue(SpecialFile.isSpecial(mode: mode | 0o644))
    }
    for mode in [S_IFREG, S_IFDIR, S_IFLNK] {
      XCTAssertFalse(SpecialFile.isSpecial(mode: mode | 0o644))
    }
    let folder = try sandbox.dir("kinds")
    let made = try pipe("pipe", in: folder)
    let link = folder.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: made)
    XCTAssertTrue(SpecialFile.isSpecial(made))
    XCTAssertFalse(SpecialFile.isSpecial(link), "the link itself is a link")
    XCTAssertFalse(SpecialFile.isSpecial(folder))
    XCTAssertFalse(SpecialFile.isSpecial(folder.appendingPathComponent("missing")))
  }

  // MARK: Copy and move

  func testACopyLeavesAPipeOutAndCopiesTheRest() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let plan = scanner.scan(kind: .copy, sources: [album], destination: dest)

    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/a.txt"])
    XCTAssertEqual(record.failures.map(\.source.lastPathComponent), ["pipe"])
    XCTAssertTrue(record.failures[0].reason.contains("pipe, a socket or a device"))
    XCTAssertEqual(record.created.map(\.url.lastPathComponent), ["Album"], "Undo takes the copy")
    XCTAssertTrue(isPipe(album.appendingPathComponent("pipe")))
  }

  func testAPipeChosenItselfIsNotCopied() async throws {
    let from = try sandbox.dir("from")
    let chosen = try pipe("pipe", in: from)
    let dest = try sandbox.dir("dest")
    let plan = scanner.scan(kind: .copy, sources: [chosen], destination: dest)

    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(record.failures.map(\.source), [chosen])
    XCTAssertTrue(record.failures[0].reason.contains("pipe, a socket or a device"))
    XCTAssertEqual(treeSnapshot(dest), [])
    XCTAssertNil(record.undoOperation)
  }

  func testAMoveToAnotherVolumeLeavesAPipeAndItsFolderInTheOriginal() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let plan = OperationPlan(
      kind: .move, destination: dest,
      steps: [
        TransferStep(
          source: album, destination: dest.appendingPathComponent("Album"), isDirectory: true,
          sameVolume: false, autoKeepBoth: false)
      ],
      conflicts: [], rejected: [], totalItems: 3)

    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(treeSnapshot(dest), ["Album", "Album/a.txt"])
    XCTAssertEqual(treeSnapshot(album), ["pipe"], "the file went, the pipe holds its folder")
    XCTAssertEqual(
      record.failures.map(\.source.lastPathComponent), ["pipe"], "one reason, the true one")
  }

  func testAMoveWithinTheVolumeTakesAPipeAlong() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let plan = scanner.scan(kind: .move, sources: [album], destination: dest)

    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(record.failures, [])
    XCTAssertTrue(isPipe(dest.appendingPathComponent("Album/pipe")), "a rename reads nothing")
  }

  // MARK: Packages

  /// `Tool.app` with one file and one pipe inside.
  private func package() throws -> URL {
    let package = try sandbox.dir("Tool.app", in: try sandbox.dir("from"))
    let contents = try sandbox.dir("Contents", in: package)
    try Data("a".utf8).write(to: contents.appendingPathComponent("a.txt"))
    try pipe("pipe", in: contents)
    return package
  }

  func testACopyOfAPackageLeavesItsPipeOutAndNoHalfPackageBehind() async throws {
    let package = try package()
    let dest = try sandbox.dir("dest")
    let plan = scanner.scan(kind: .copy, sources: [package], destination: dest)

    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(
      treeSnapshot(dest), ["Tool.app", "Tool.app/Contents", "Tool.app/Contents/a.txt"])
    XCTAssertEqual(record.failures.map(\.source.lastPathComponent), ["pipe"])
    XCTAssertEqual(record.created.map(\.url.lastPathComponent), ["Tool.app"], "Undo takes the copy")
  }

  func testAMoveOfAPackageToAnotherVolumeKeepsItsPipeInTheOriginal() async throws {
    let package = try package()
    let dest = try sandbox.dir("dest")
    let plan = OperationPlan(
      kind: .move, destination: dest,
      steps: [
        TransferStep(
          source: package, destination: dest.appendingPathComponent("Tool.app"),
          isDirectory: true, sameVolume: false, autoKeepBoth: false)
      ],
      conflicts: [], rejected: [], totalItems: 1)

    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(
      treeSnapshot(dest), ["Tool.app", "Tool.app/Contents", "Tool.app/Contents/a.txt"])
    XCTAssertEqual(treeSnapshot(package), ["Contents", "Contents/pipe"])
    XCTAssertEqual(
      record.failures.map(\.source.lastPathComponent), ["pipe"], "one reason, the true one")
  }

  func testThePackageCopierNamesWhatItPassedOver() throws {
    let package = try package()
    let target = try sandbox.dir("dest").appendingPathComponent("Tool.app")
    let passedOver = try FileCopier().copyPackage(package, to: target) { _, _ in }
    XCTAssertEqual(passedOver.map(\.lastPathComponent), ["pipe"])
    XCTAssertEqual(treeSnapshot(target), ["Contents", "Contents/a.txt"])
  }

  func testALockedPackageWithAPipeIsRefusedWholeNotCopiedByHalf() throws {
    let package = try package()
    let locked = package.appendingPathComponent("Contents/a.txt")
    XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
    defer { chflags(locked.path, 0) }
    let dest = try sandbox.dir("dest")
    XCTAssertThrowsError(
      try FileCopier().copyPackage(package, to: dest.appendingPathComponent("Tool.app")) { _, _ in }
    ) { error in
      XCTAssertEqual((error as? SpecialFile.NotCopied)?.name, "pipe")
    }
    XCTAssertEqual(treeSnapshot(dest), [])
  }

  // MARK: Compress

  func testCompressRefusesAFolderThatHoldsAPipeAndLeavesNothingBehind() async throws {
    let album = try album()
    let folder = album.deletingLastPathComponent()
    do {
      _ = try await ArchiveService().zip([album], into: folder)
      XCTFail("the archiver would wait on the pipe for ever")
    } catch let error as ArchiveError {
      XCTAssertEqual(error, .specialFile(name: "pipe"))
      XCTAssertEqual(
        error.localizedDescription,
        "“\(NameDirection.isolated("pipe"))” is a pipe, a socket or a device and can’t be compressed."
      )
    }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["Album"], "no partial archive")
  }

  func testCompressRefusesAPipeAmongSeveralItems() async throws {
    let from = try sandbox.dir("from")
    let file = try sandbox.file("a.txt", bytes: 3, in: from)
    let chosen = try pipe("pipe", in: from)
    do {
      _ = try await ArchiveService().zip([file, chosen], into: from)
      XCTFail("a pipe cannot be archived")
    } catch let error as ArchiveError {
      XCTAssertEqual(error, .specialFile(name: "pipe"))
    }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: from.path).sorted(), ["a.txt", "pipe"])
  }

  func testAFolderWithoutSpecialFilesStillCompresses() async throws {
    let from = try sandbox.dir("from")
    let album = try sandbox.dir("Album", in: from)
    try sandbox.file("a.txt", bytes: 3, in: album)
    try fm.createSymbolicLink(
      atPath: album.appendingPathComponent("link").path, withDestinationPath: "a.txt")
    let archive = try await ArchiveService().zip([album], into: from)
    XCTAssertEqual(archive.lastPathComponent, "Album.zip")
  }

  // MARK: Upload

  func testAnUploadPassesOverAPipeInsideAFolder() async throws {
    let album = try album()
    let sent = LockedList<String>()
    let made = LockedList<String>()
    let steps = LockedList<Bool>()
    try await RemoteTransfers.upload(
      album, to: try XCTUnwrap(URL(string: "webdav://host/Album/")),
      makeFolder: { made.append($0.lastPathComponent) },
      putFile: { local, _ in sent.append(local.lastPathComponent) },
      advance: { steps.append(true) })
    XCTAssertEqual(sent.items, ["a.txt"], "read as a file, the pipe would hang the upload")
    XCTAssertEqual(made.items, ["Album"])
    XCTAssertEqual(steps.items.count, 3, "it still counts, or the bar never fills")
  }

  func testAnUploadOfAPipeItselfIsRefused() async throws {
    let chosen = try pipe("pipe", in: try sandbox.dir("from"))
    do {
      try await RemoteTransfers.upload(
        chosen, to: try XCTUnwrap(URL(string: "webdav://host/pipe")),
        makeFolder: { _ in XCTFail("nothing is made") },
        putFile: { _, _ in XCTFail("nothing is sent") }, advance: {})
      XCTFail("the user must hear that nothing went up")
    } catch let error as SpecialFile.NotCopied {
      XCTAssertEqual(error.name, "pipe")
    }
  }

  func testAnUploadBodyThatIsAPipeIsRefusedBeforeItIsRead() throws {
    let folder = try sandbox.dir("from")
    let made = try pipe("body", in: folder)
    XCTAssertThrowsError(try SigV4.sha256(ofFile: made))
    XCTAssertThrowsError(try SpecialFile.openRegularFile(made))

    let file = try sandbox.file("a.txt", bytes: 3, in: folder)
    let link = folder.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertEqual(try SpecialFile.openRegularFile(file).readToEnd()?.count, 3)
    XCTAssertEqual(
      try SpecialFile.openRegularFile(link).readToEnd()?.count, 3, "a link is followed")
    XCTAssertThrowsError(try SpecialFile.openRegularFile(folder))
  }

  // MARK: Archives

  func testAPipeNamedLikeAnArchiveIsNeverOpened() throws {
    let folder = try sandbox.dir("from")
    let made = try pipe("backup.zip", in: folder)
    XCTAssertThrowsError(try ArchiveIndexCache.key(for: made))
    XCTAssertThrowsError(try ArchiveIndexCache(capacity: 2).open(made))

    // A link to a real archive is still followed.
    let album = try sandbox.dir("Album", in: folder)
    try sandbox.file("a.txt", bytes: 3, in: album)
    let link = folder.appendingPathComponent("link.zip")
    try fm.createSymbolicLink(
      at: link, withDestinationURL: folder.appendingPathComponent("real.zip"))
    XCTAssertThrowsError(try ArchiveIndexCache.key(for: link), "the link leads nowhere yet")
    try Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)).write(
      to: folder.appendingPathComponent("real.zip"))
    XCTAssertNoThrow(try ArchiveIndexCache.key(for: link))
  }
}
