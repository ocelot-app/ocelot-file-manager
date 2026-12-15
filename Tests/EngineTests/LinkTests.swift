import XCTest

/// Symbolic links and Finder aliases.
final class LinkTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private let noNetwork = MountTable(networkMountPoints: [])

  @discardableResult
  private func link(_ name: String, to destination: String, in dir: URL? = nil) throws -> URL {
    try makeSymbolicLink(name, to: destination, in: dir ?? sandbox.root)
  }

  private func listed(_ name: String, in dir: URL? = nil) throws -> FileItem {
    let items = try DirectoryLoader.loadSync(dir ?? sandbox.root, includeHidden: true)
    return try XCTUnwrap(items.first { $0.name == name }, "\(name) not listed")
  }

  // MARK: PathResolver

  func testResolverFollowsRelativeAndAbsoluteChainsPhysically() throws {
    let real = try sandbox.dir("real/inner")
    try link("hop1", to: "hop2")
    try link("hop2", to: real.deletingLastPathComponent().path)
    let resolved = PathResolver.resolve(sandbox.root.path + "/hop1/inner", mounts: noNetwork)
    XCTAssertNil(resolved.failure)
    XCTAssertFalse(resolved.reachesNetwork)
    XCTAssertTrue(FSIdentity.isSameFile(URL(fileURLWithPath: resolved.path), real))

    // `..` after a link leaves the TARGET, like the kernel does.
    try sandbox.dir("other/deep")
    try link("intoDeep", to: "other/deep")
    let up = PathResolver.resolve(sandbox.root.path + "/intoDeep/..", mounts: noNetwork)
    XCTAssertTrue(
      FSIdentity.isSameFile(
        URL(fileURLWithPath: up.path), sandbox.root.appendingPathComponent("other")))
  }

  func testResolverReportsMissingCyclesAndStopsAtNetworkMounts() throws {
    try link("dangling", to: "nowhere")
    XCTAssertEqual(
      PathResolver.resolve(sandbox.root.path + "/dangling", mounts: noNetwork).failure, .missing)

    try link("a", to: "b")
    try link("b", to: "a")
    XCTAssertEqual(
      PathResolver.resolve(sandbox.root.path + "/a", mounts: noNetwork).failure, .cycle)

    // A local link into a "network" mount: the walk stops before touching it.
    let share = try sandbox.dir("share")
    try link("toShare", to: share.path + "/sub/file.txt")
    let mounts = MountTable(networkMountPoints: [share.resolvingSymlinksInPath().path, share.path])
    let remote = PathResolver.resolve(sandbox.root.path + "/toShare", mounts: mounts)
    XCTAssertTrue(remote.reachesNetwork)
    XCTAssertNil(remote.failure, "sub/file.txt does not exist, but it is never looked up")
  }

  // MARK: Listing

  func testFolderAndFileLinksDescribeTheirTargets() throws {
    let folder = try sandbox.dir("Projects")
    let file = try sandbox.file("report.txt", bytes: 1_234)
    try link("projects link", to: folder.path)
    try link("report link", to: "report.txt")

    let folderLink = try listed("projects link")
    XCTAssertEqual(folderLink.link?.kind, .symlink)
    XCTAssertEqual(folderLink.link?.target, .folder)
    XCTAssertTrue(folderLink.isLinkToFolder && folderLink.canEnter && folderLink.sortsAsFolder)
    XCTAssertFalse(folderLink.isNavigable, "isNavigable stays real folders only")
    XCTAssertFalse(
      folderLink.isDirectory, "the link itself is not a directory: copy/move treat it as a link")
    XCTAssertEqual(
      folderLink.kindDescription,
      FileItem.kindDescription(forType: nil, isDirectory: true, isPackage: false))

    let fileLink = try listed("report link")
    XCTAssertEqual(fileLink.link?.target, .file)
    XCTAssertEqual(fileLink.size, 1_234, "Size shows the target's size")
    XCTAssertEqual(fileLink.link?.rawTarget, "report.txt", "the relative text is kept")
    XCTAssertEqual(fileLink.link?.targetURL?.standardizedFileURL, file.standardizedFileURL)
    XCTAssertFalse(fileLink.canEnter)
  }

  func testBrokenCyclicAndAncestorLinks() throws {
    try link("broken", to: "gone.txt")
    let broken = try listed("broken")
    XCTAssertEqual(broken.link?.target, .missing)
    XCTAssertTrue(broken.isBrokenLink)
    XCTAssertFalse(broken.canEnter)

    try link("self", to: "self")
    XCTAssertEqual(try listed("self").link?.target, .cycle)

    try link("here", to: ".")
    try link("parent", to: "..")
    try link("root", to: "/")
    for name in ["here", "parent", "root"] {
      let item = try listed(name)
      XCTAssertEqual(item.link?.target, .folder, name)
      XCTAssertTrue(item.link?.pointsToAncestor ?? false, "\(name) loops back: a leaf in the tree")
      XCTAssertTrue(item.canEnter, "entering it once is harmless")
    }
    let sibling = try sandbox.dir("sibling")
    try link("toSibling", to: sibling.path)
    XCTAssertFalse(try listed("toSibling").link?.pointsToAncestor ?? true)
  }

  func testLinkIntoANetworkVolumeIsNotFollowedWhileListing() throws {
    let share = try sandbox.dir("share")
    let link = try link("remote", to: share.path + "/folder")
    let mounts = MountTable(networkMountPoints: [share.resolvingSymlinksInPath().path, share.path])
    let info = LinkResolver.resolveSymlink(at: link, mounts: mounts)
    XCTAssertEqual(info.target, .remote)
    XCTAssertFalse(
      FileItem(url: link, isDirectory: false, isSymlink: true).withLink(info).canEnter,
      "a remote target is probed with a timeout on open, not guessed")
  }

  func testAliasesAreListedWithTheirStoredTarget() throws {
    let folder = try sandbox.dir("Originals")
    let file = try sandbox.file("photo.txt", bytes: 10)
    let ops = FileOperations()
    let folderAlias = try ops.createAlias(to: folder, in: sandbox.root)
    let fileAlias = try ops.createAlias(to: file, in: sandbox.root)
    XCTAssertEqual(folderAlias.lastPathComponent, "Originals alias")

    let listedFolder = try listed(folderAlias.lastPathComponent)
    XCTAssertEqual(listedFolder.link?.kind, .alias)
    XCTAssertEqual(listedFolder.link?.target, .folder)
    XCTAssertFalse(listedFolder.isSymlink)
    XCTAssertEqual(try listed(fileAlias.lastPathComponent).link?.target, .file)

    try FileManager.default.removeItem(at: file)
    XCTAssertEqual(
      try listed(fileAlias.lastPathComponent).link?.target, .missing,
      "the stored path is gone (a full alias resolution may still find a moved original on open)")

    let hostile = sandbox.root.appendingPathComponent("not an alias")
    try Data(repeating: 0x42, count: 64).write(to: hostile)
    XCTAssertEqual(
      LinkResolver.readAlias(at: hostile, fileSize: 64, mounts: noNetwork).target, .missing)
    XCTAssertEqual(
      LinkResolver.readAlias(at: hostile, fileSize: 5_000_000, mounts: noNetwork).target,
      .missing,
      "oversized files are never read as bookmarks")
  }

  func testFoldersFirstPutsFolderLinksWithFolders() throws {
    try sandbox.dir("b-folder")
    try sandbox.file("a-file.txt")
    try link("c-link", to: "b-folder")
    let sorted = SortSpec(field: .name, ascending: true, dirsFirst: true)
      .sorted(try DirectoryLoader.loadSync(sandbox.root, includeHidden: false))
    XCTAssertEqual(sorted.map(\.name), ["b-folder", "c-link", "a-file.txt"])
  }

  // MARK: Creating, editing, operations

  func testMakeAliasNamesCollisionsAndADanglingLinkKeepsItsName() throws {
    let target = try sandbox.file("notes.txt")
    let ops = FileOperations()
    let first = try ops.createAlias(to: target, in: sandbox.root)
    XCTAssertEqual(first.lastPathComponent, "notes.txt alias")
    let again = try ops.createAlias(to: target, in: sandbox.root)
    XCTAssertEqual(again.lastPathComponent, "notes.txt alias 2")

    try link("other alias", to: "missing")  // dangling: fileExists says no, but the name is taken
    let other = try sandbox.file("other")
    let third = try ops.createAlias(to: other, in: sandbox.root)
    XCTAssertEqual(third.lastPathComponent, "other alias 2")
    XCTAssertEqual(try listed("other alias 2").link?.kind, .alias)
    XCTAssertThrowsError(
      try ops.createAlias(
        to: sandbox.root.appendingPathComponent("does-not-exist"), in: sandbox.root),
      "an alias needs an existing original")
  }

  func testRetargetIsUndoableAndValidatesTheText() throws {
    let a = try sandbox.dir("a")
    try sandbox.dir("b")
    let pointer = try link("pointer", to: a.path)
    let ops = FileOperations()
    XCTAssertThrowsError(try ops.retarget(pointer, to: ""))
    XCTAssertThrowsError(try ops.retarget(pointer, to: String(repeating: "x", count: 2_000)))

    let result = try ops.retarget(pointer, to: "b")
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: pointer.path), "b")

    var stack = UndoStack()
    stack.push(
      .composite(
        title: "Edit Link", [.trash([result.old]), .create(title: "Edit Link", [.of(result.new)])]))
    try stack.undo(using: ops)
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: pointer.path), a.path,
      "the old link is back")
  }

  func testCopyingALinkCopiesTheLinkAndABrokenLinkIsStillCopied() async throws {
    let big = try sandbox.dir("big")
    try sandbox.file("payload", bytes: 100_000, in: big)
    let source = try sandbox.dir("source")
    try link("toBig", to: big.path, in: source)
    try link("broken", to: "nowhere", in: source)
    let destination = try sandbox.dir("destination")

    let plan = ConflictScanner().scan(
      kind: .copy,
      sources: [source.appendingPathComponent("toBig"), source.appendingPathComponent("broken")],
      destination: destination)
    XCTAssertTrue(
      plan.rejected.isEmpty, "a broken link is an item, not a missing one: \(plan.rejected)")
    _ = try await OperationEngine().execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in
    }
    let copied = destination.appendingPathComponent("toBig")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: copied.path), big.path,
      "copied as a link")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: destination.appendingPathComponent("broken").path), "nowhere")
  }

  func testWalksDoNotDescendIntoLinks() throws {
    let big = try sandbox.dir("big")
    try sandbox.file("needle.txt", bytes: 50_000, in: big)
    let start = try sandbox.dir("start")
    try link("toBig", to: big.path, in: start)
    try link("loop", to: "..", in: start)

    var found: [FileItem] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "needle"), root: start, includeHidden: false, batchSize: 10
    ) { found += $0 }
    XCTAssertTrue(found.isEmpty, "search lists links but never walks into them")
    var named: [FileItem] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "toBig"), root: start, includeHidden: false, batchSize: 10
    ) { named += $0 }
    XCTAssertEqual(
      named.first?.isLinkToFolder, true,
      "search results carry link info, so they open like the listing")

    let size = FolderSizer.walkSync(start).total
    XCTAssertLessThan(size.bytes, 50_000, "the link is counted, not what it points to")
  }

  func testRetargetAliasPointsAtTheNewOriginalAndUndoRestoresTheOldOne() throws {
    let first = try sandbox.dir("First")
    let second = try sandbox.dir("Second")
    let ops = FileOperations()
    let alias = try ops.createAlias(to: first, in: sandbox.root)
    let result = try ops.retargetAlias(alias, to: second)
    XCTAssertEqual(result.new, alias, "same name, new original")
    XCTAssertEqual(try listed("First alias").link?.targetURL?.lastPathComponent, "Second")

    var stack = UndoStack()
    stack.push(
      .composite(
        title: "Edit Link", [.trash([result.old]), .create(title: "Edit Link", [.of(result.new)])]))
    try stack.undo(using: ops)
    XCTAssertEqual(
      try listed("First alias").link?.targetURL?.lastPathComponent, "First",
      "Undo brings back the old alias")
    XCTAssertThrowsError(
      try ops.retargetAlias(alias, to: sandbox.root.appendingPathComponent("missing")),
      "a new original must exist; the alias stays as it was")
    XCTAssertEqual(try listed("First alias").link?.targetURL?.lastPathComponent, "First")
  }

  func testASymbolicLinkPointsAtTheAbsoluteTargetAndNeverOverwrites() throws {
    let ops = FileOperations()
    let target = try sandbox.dir("Target")
    let dir = try sandbox.dir("links")
    let link = try ops.createSymbolicLink(to: target, in: dir)
    XCTAssertEqual(link.lastPathComponent, "Target")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: link.path),
      target.standardizedFileURL.path)
    let second = try ops.createSymbolicLink(to: target, in: dir)
    XCTAssertEqual(second.lastPathComponent, "Target 2", "an existing name is never replaced")
    let broken = sandbox.root.appendingPathComponent("gone-\(UUID().uuidString)")
    XCTAssertNoThrow(
      try ops.createSymbolicLink(to: broken, in: dir),
      "a link to a missing target is still a link (like ln -s)")
  }
}
