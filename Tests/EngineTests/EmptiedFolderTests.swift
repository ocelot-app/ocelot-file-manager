import XCTest

/// The source folder of a merging move: removed without the Trash, and made
/// again by Undo as it was.
final class EmptiedFolderTests: XCTestCase {
  var sandbox: Sandbox!
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func merge(
    _ source: URL, into destination: URL, policy: Resolution = .keepBoth
  ) async throws -> CompletedRecord {
    let plan = ConflictScanner().scan(kind: .move, sources: [source], destination: destination)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    return try await OperationEngine().execute(
      plan: plan, resolutions: [conflict.id: .merge], mergePolicy: policy
    ) { _ in }
  }

  /// `Docs` with one file, and `dest/Docs` to merge it into.
  private func twoFolders() throws -> (source: URL, destination: URL) {
    let source = try sandbox.dir("Docs")
    try sandbox.file("a.txt", bytes: 3, in: source)
    let destination = try sandbox.dir("dest")
    try sandbox.dir("Docs", in: destination)
    return (source, destination)
  }

  func testUndoGivesBackTagsIconAndDate() async throws {
    let (source, destination) = try twoFolders()
    let tag = Data("a tag".utf8)
    let tagName = "com.apple.metadata:_kMDItemUserTags"
    let fork = Data(repeating: 7, count: 5_000)
    let icon = source.appendingPathComponent("Icon\r")
    try Data().write(to: icon)
    try CustomIcons.restore(
      CustomIconState(
        hasCustomIcon: true, resourceFork: nil,
        iconFile: .init(resourceFork: fork, finderInfo: nil)), to: source)
    try CustomIcons.setXattr(tagName, tag, on: source.path)
    try Data("look".utf8).write(to: source.appendingPathComponent(".DS_Store"))
    let born = Date(timeIntervalSince1970: 1_000_000_000)
    try FileManager.default.setAttributes([.creationDate: born], ofItemAtPath: source.path)

    let record = try await merge(source, into: destination)
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(record.trashedSources, [], "nothing in the Trash")
    XCTAssertFalse(sandbox.exists(source))

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertTrue(sandbox.exists(source.appendingPathComponent("a.txt")))
    XCTAssertEqual(try CustomIcons.xattr(tagName, of: source.path), tag)
    XCTAssertTrue(CustomIcons.hasCustomIcon(source))
    XCTAssertEqual(try CustomIcons.snapshot(source).iconFile?.resourceFork, fork)
    XCTAssertEqual(
      try Data(contentsOf: source.appendingPathComponent(".DS_Store")), Data("look".utf8))
    let created = try FileManager.default.attributesOfItem(atPath: source.path)[.creationDate]
    XCTAssertEqual(created as? Date, born)
  }

  func testUndoGivesBackPermissionsAndTheAccessList() async throws {
    let (source, destination) = try twoFolders()
    let rule = ACLEntry(
      principal: try XCTUnwrap(Principal.user(geteuid())),
      allow: true, rights: [.readAttributes], inheritance: ACLInheritance())
    var change = PermissionChange.acl(ACL(entries: [rule]))
    change.modeClear = 0o077
    _ = try PermissionService().apply(change, to: source)
    let permissions = try PermissionService().read(source).snapshot

    let record = try await merge(source, into: destination)
    XCTAssertEqual(record.emptiedSources.count, 1)
    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(try PermissionService().read(source).snapshot, permissions)
    XCTAssertTrue(sandbox.exists(source.appendingPathComponent("a.txt")))
  }

  /// Inner before outer when removing, outer before inner when making again.
  func testNestedFoldersGoAndComeBackAnyNumberOfTimes() async throws {
    let source = try sandbox.dir("Docs")
    let inner = try sandbox.dir("inner", in: source)
    let deep = try sandbox.dir("deep", in: inner)
    try sandbox.file("a.txt", bytes: 1, in: deep)
    let destination = try sandbox.dir("dest")
    let twin = try sandbox.dir("inner", in: try sandbox.dir("Docs", in: destination))
    try sandbox.dir("deep", in: twin)
    let before = treeSnapshot(sandbox.root)

    let record = try await merge(source, into: destination)
    XCTAssertEqual(record.emptiedSources.map(\.url.lastPathComponent), ["deep", "inner", "Docs"])
    let after = treeSnapshot(sandbox.root)
    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    for _ in 0..<2 {
      try stack.undo(using: ops)
      XCTAssertEqual(treeSnapshot(sandbox.root), before)
      try stack.redo(using: ops)
      XCTAssertEqual(treeSnapshot(sandbox.root), after)
    }
  }

  func testRedoLeavesAFolderThatHoldsSomethingNew() async throws {
    let (source, destination) = try twoFolders()
    let record = try await merge(source, into: destination)
    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    let new = try sandbox.file("new.txt", bytes: 9, in: source)
    try stack.redo(using: ops)
    XCTAssertTrue(sandbox.exists(new))
    XCTAssertTrue(sandbox.exists(destination.appendingPathComponent("Docs/a.txt")))
    try stack.undo(using: ops)
    XCTAssertTrue(sandbox.exists(source.appendingPathComponent("a.txt")))
    XCTAssertTrue(sandbox.exists(new))
  }

  func testUndoUsesAFolderTheUserMadeThereSince() async throws {
    let (source, destination) = try twoFolders()
    let record = try await merge(source, into: destination)
    try sandbox.dir("Docs")
    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertTrue(sandbox.exists(source.appendingPathComponent("a.txt")))
    try stack.redo(using: ops)
    XCTAssertTrue(sandbox.exists(source), "that folder is the user's, not the merge's")
  }

  func testUndoStopsAtAFileUnderTheFoldersNameAndLosesNothing() async throws {
    let (source, destination) = try twoFolders()
    let record = try await merge(source, into: destination)
    try sandbox.file("Docs", bytes: 4)
    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    XCTAssertThrowsError(try stack.undo(using: ops))
    XCTAssertEqual(try Data(contentsOf: source).count, 4)
    XCTAssertTrue(sandbox.exists(destination.appendingPathComponent("Docs/a.txt")))
  }

  /// What cannot be made again as it was is kept in the Trash.
  func testAFolderThatCannotBeRememberedGoesToTheTrash() async throws {
    let (source, destination) = try twoFolders()
    let view = source.appendingPathComponent(".DS_Store")
    let tooMuchToRemember = 5 * 1_024 * 1_024
    try Data(count: tooMuchToRemember).write(to: view)

    let record = try await merge(source, into: destination)
    XCTAssertEqual(record.emptiedSources, [])
    XCTAssertEqual(record.trashedSources.count, 1)
    XCTAssertFalse(sandbox.exists(source))
    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(try Data(contentsOf: view).count, tooMuchToRemember)
    XCTAssertTrue(sandbox.exists(source.appendingPathComponent("a.txt")))
  }

  func testAFolderMacOSNeedsIsNeverRemoved() throws {
    let home = try sandbox.dir("home")
    EssentialFolders.testHome = home
    defer { EssentialFolders.testHome = nil }
    let downloads = try sandbox.dir("Downloads", in: home)
    let emptied = try XCTUnwrap(EmptiedFolder(remembering: downloads))
    XCTAssertThrowsError(try ops.remove(emptied))
    XCTAssertTrue(sandbox.exists(downloads))
  }

  /// Both folders were looked at, so both have a view file. It describes its
  /// own folder: neither a second one nor a leftover folder may come of it.
  func testTheSystemsFilesInBothFoldersNeverClash() async throws {
    for policy in [Resolution.keepBoth, .skip, .replace] {
      let (source, destination) = try twoFolders()
      let merged = destination.appendingPathComponent("Docs")
      for name in [".DS_Store", "Icon\r"] {
        try Data("source".utf8).write(to: source.appendingPathComponent(name))
        try Data("merged".utf8).write(to: merged.appendingPathComponent(name))
      }
      let before = treeSnapshot(sandbox.root)
      let record = try await merge(source, into: destination, policy: policy)
      XCTAssertFalse(sandbox.exists(source), "\(policy)")
      XCTAssertEqual(record.trashed, [], "\(policy)")
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: merged.path).sorted(),
        [".DS_Store", "Icon\r", "a.txt"], "\(policy)")
      XCTAssertEqual(
        try Data(contentsOf: merged.appendingPathComponent(".DS_Store")), Data("merged".utf8))

      var stack = UndoStack()
      stack.push(try XCTUnwrap(record.undoOperation))
      try stack.undo(using: ops)
      XCTAssertEqual(treeSnapshot(sandbox.root), before, "\(policy)")
      XCTAssertEqual(
        try Data(contentsOf: source.appendingPathComponent(".DS_Store")), Data("source".utf8))
      try FileManager.default.removeItem(at: source)
      try FileManager.default.removeItem(at: destination)
    }
  }

  func testAFolderThatIsNotEmptyAnyMoreStaysWhole() throws {
    let folder = try sandbox.dir("Docs")
    try sandbox.file(".DS_Store", bytes: 3, in: folder)
    let emptied = try XCTUnwrap(EmptiedFolder(remembering: folder))
    try sandbox.file("late.txt", in: folder)
    XCTAssertFalse(try ops.remove(emptied))
    XCTAssertEqual(treeSnapshot(folder).count, 2)
  }

  func testARefusedRemovalPutsTheSystemsFilesBack() throws {
    let parent = try sandbox.dir("parent")
    let folder = try sandbox.dir("Docs", in: parent)
    let view = try sandbox.file(".DS_Store", bytes: 3, in: folder)
    let emptied = try XCTUnwrap(EmptiedFolder(remembering: folder))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
    }
    XCTAssertThrowsError(try ops.remove(emptied))
    XCTAssertEqual(try Data(contentsOf: view).count, 3)
  }

  func testAStepNamesTheFoldersItRemovedAndTheirParents() throws {
    let folder = try sandbox.dir("Docs")
    let op = FileOp.emptiedFolders([try XCTUnwrap(EmptiedFolder(remembering: folder))])
    XCTAssertEqual(op.removedPaths, [folder.standardizedFileURL.path])
    XCTAssertEqual(op.affectedDirectories, [sandbox.root.standardizedFileURL])
    XCTAssertFalse(op.isEmpty)
    XCTAssertTrue(FileOp.emptiedFolders([]).isEmpty)
    XCTAssertTrue(FileOp.remadeFolders([]).isEmpty)
  }
}
