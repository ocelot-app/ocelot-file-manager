import XCTest

/// Edge cases and data-safety guarantees around links: nothing a
/// user does to a link may reach its target, no walk may loop, no lookup may
/// wander onto a share, and hostile link data never crashes the listing.
final class LinkSafetyTests: XCTestCase {
  var sandbox: Sandbox!
  /// Folders whose permissions a test removed; restored before cleanup.
  var locked: [URL] = []
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() {
    for url in locked {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    sandbox.tearDown()
  }

  private let noNetwork = MountTable(networkMountPoints: [])

  @discardableResult
  private func link(_ name: String, to destination: String, in dir: URL? = nil) throws -> URL {
    try makeSymbolicLink(name, to: destination, in: dir ?? sandbox.root)
  }

  private func listed(_ name: String, in dir: URL? = nil) throws -> FileItem {
    let items = try DirectoryLoader.loadSync(dir ?? sandbox.root, includeHidden: true)
    return try XCTUnwrap(items.first { $0.name == name }, "\(name) not listed")
  }

  // MARK: Listing through a link

  func testAFolderReachedThroughALinkListsWithTheLinkPath() throws {
    let target = try sandbox.dir("Target")
    try sandbox.file("a.txt", in: target)
    let entry = try link("entry", to: target.path)
    // Foundation alone refuses this (ENOTDIR): the last component is a link.
    XCTAssertThrowsError(
      try FileManager.default.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil))
    let items = try DirectoryLoader.loadSync(entry, includeHidden: false)
    XCTAssertEqual(items.map(\.name), ["a.txt"])
    XCTAssertEqual(
      items.first?.id, entry.appendingPathComponent("a.txt").path, "ids keep the link's path")

    var found: [FileItem] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "a.txt"), root: entry, includeHidden: false, batchSize: 10
    ) { found += $0 }
    XCTAssertEqual(
      found.map(\.id), [entry.appendingPathComponent("a.txt").path],
      "search under a link reports link paths")
  }

  // MARK: Mutations never reach the target

  func testDeletingAndTrashingALinkLeaveTheTargetAlone() throws {
    let target = try sandbox.dir("Precious")
    let payload = try sandbox.file("data.bin", bytes: 10, in: target)
    let ops = FileOperations()

    let doomed = try link("delete me", to: target.path)
    try ops.deletePermanently([doomed])
    XCTAssertFalse(FSIdentity.exists(doomed))
    XCTAssertTrue(
      sandbox.exists(payload), "deleting a link to a folder must not delete the folder's contents")

    let trashedLink = try link("trash me", to: target.path)
    let records = try ops.trash([trashedLink])
    XCTAssertTrue(sandbox.exists(payload))
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: records[0].trashed.path),
      target.path,
      "the Trash holds the link itself, ready for Undo")

    let renamed = try ops.rename(try link("rename me", to: target.path), to: "renamed")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: renamed.path), target.path)
    XCTAssertTrue(sandbox.exists(payload))
  }

  func testReplacingADestinationThatIsALinkReplacesOnlyTheLink() async throws {
    let precious = try sandbox.dir("Precious")
    let payload = try sandbox.file("keep.txt", bytes: 5, in: precious)
    let destination = try sandbox.dir("destination")
    try link("report", to: precious.path, in: destination)
    let incoming = try sandbox.file("report", bytes: 3, in: try sandbox.dir("incoming"))

    let plan = ConflictScanner().scan(kind: .copy, sources: [incoming], destination: destination)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    XCTAssertFalse(conflict.bothDirectories, "a link to a folder is not a folder to merge into")
    let record = try await OperationEngine().execute(
      plan: plan, resolutions: [conflict.id: .replace], mergePolicy: .skip
    ) { _ in }
    XCTAssertEqual(record.trashed.count, 1, "the link at the destination went to the Trash")
    XCTAssertTrue(sandbox.exists(payload), "Replace trashed the link, not the folder it pointed to")
    let landed = destination.appendingPathComponent("report")
    XCTAssertNil(
      try? FileManager.default.destinationOfSymbolicLink(atPath: landed.path),
      "a plain file took the name")
  }

  func testMovingAFolderIntoALinkThatPointsInsideItIsRejected() throws {
    let folder = try sandbox.dir("Folder")
    let inner = try sandbox.dir("inner", in: folder)
    let sneaky = try link("sneaky", to: inner.path)
    let plan = ConflictScanner().scan(kind: .move, sources: [folder], destination: sneaky)
    XCTAssertEqual(
      plan.rejected.map(\.source), [folder.standardizedFileURL],
      "moving into yourself through a link is data loss")
    XCTAssertTrue(plan.steps.isEmpty)
  }

  func testCopyingAFolderWithALoopLinkInsideTerminates() async throws {
    let folder = try sandbox.dir("Looped")
    try sandbox.file("x.txt", in: folder)
    try link("up", to: "..", in: folder)
    try link("self", to: ".", in: folder)
    let destination = try sandbox.dir("copies")
    let plan = ConflictScanner().scan(kind: .copy, sources: [folder], destination: destination)
    XCTAssertLessThan(plan.totalItems, 10, "counting does not walk into the loop")
    _ = try await OperationEngine().execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in
    }
    let copied = destination.appendingPathComponent("Looped")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: copied.appendingPathComponent("up").path), "..")
    XCTAssertTrue(sandbox.exists(copied.appendingPathComponent("x.txt")))
  }

  // MARK: Resolution limits

  func testChainsUpToTheKernelLimitResolveAndOneMoreIsACycle() throws {
    // Physical paths only: the temp folder's own `/var` → `/private/var` link would count as a hop.
    // (`resolvingSymlinksInPath` would strip `/private` again, so ask the resolver itself.)
    let root = URL(fileURLWithPath: PathResolver.resolve(sandbox.root.path, mounts: noNetwork).path)
    let target = try sandbox.dir("end", in: root)
    var previous = target.path
    for hop in 0..<PathResolver.maxHops {
      previous = try link("hop\(hop)", to: previous, in: root).path
    }
    let atLimit = PathResolver.resolve(previous, mounts: noNetwork)
    XCTAssertNil(atLimit.failure)
    XCTAssertTrue(FSIdentity.isSameFile(URL(fileURLWithPath: atLimit.path), target))
    let beyond = try link("one-too-many", to: previous, in: root)
    XCTAssertEqual(PathResolver.resolve(beyond.path, mounts: noNetwork).failure, .cycle)
  }

  func testAFolderWithoutSearchPermissionOnTheWayIsUnreachable() throws {
    let closed = try sandbox.dir("closed")
    try sandbox.dir("inner", in: closed)
    let toInner = try link("toInner", to: closed.appendingPathComponent("inner").path)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
    locked.append(closed)
    guard getuid() != 0 else { throw XCTSkip("root ignores permissions") }
    XCTAssertEqual(LinkResolver.resolveSymlink(at: toInner, mounts: noNetwork).target, .unreachable)
    XCTAssertFalse(
      try listed("toInner").canEnter, "not entered blindly: the user gets an explanation")
  }

  func testUnicodeSpacesAndArchiveLikeNames() throws {
    let nfd = "Cafe\u{301} Folder"
    let folder = try sandbox.dir(nfd)
    try link("caf\u{E9} link", to: folder.path)
    XCTAssertEqual(try listed("caf\u{E9} link").link?.target, .folder)

    // A link NAMED like an archive but pointing at a folder is a folder link, never parsed as a zip.
    try link("looks.zip", to: folder.path)
    let impostor = try listed("looks.zip")
    XCTAssertFalse(impostor.isArchive)
    XCTAssertFalse(impostor.isLinkToArchive)
    XCTAssertTrue(impostor.isLinkToFolder)

    try sandbox.file("real.zip", bytes: 22)
    try link("data", to: "real.zip")
    XCTAssertTrue(try listed("data").isLinkToArchive, "the target's name decides")
  }

  func testHostileLinkTextNeverBreaksTheListing() throws {
    let weird = [
      "", String(repeating: "a/", count: 500), "../../../../../../../../etc/passwd", "\n",
      "./././.",
    ]
    for (index, text) in weird.enumerated() where !text.isEmpty {
      try link("weird\(index)", to: text)
    }
    let items = try DirectoryLoader.loadSync(sandbox.root, includeHidden: true)
    XCTAssertEqual(items.count, weird.count - 1, "every link is listed, none crashes the loader")
    XCTAssertTrue(items.allSatisfy { $0.link != nil })
    let escaping = try listed("weird2")
    XCTAssertEqual(
      escaping.link?.target, .file, "pointing outside is allowed for links — it is the user's disk")
    XCTAssertFalse(escaping.canEnter)
  }
}
