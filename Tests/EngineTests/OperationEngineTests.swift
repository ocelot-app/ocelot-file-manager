import XCTest

final class OperationEngineTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Sorted relative paths of everything under `root` — the "directory snapshot".
  private func snapshot(_ root: URL) throws -> [String] { treeSnapshot(root) }

  private func run(
    _ plan: OperationPlan, _ resolutions: [Conflict.ID: Resolution] = [:],
    mergePolicy: Resolution = .skip
  ) async throws -> CompletedRecord {
    try await engine.execute(plan: plan, resolutions: resolutions, mergePolicy: mergePolicy) { _ in
    }
  }

  func testReplaceTrashesExistingFirstAndIsUndoable() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("f.txt", bytes: 3)
    try sandbox.file("f.txt", bytes: 9, in: dest)
    let before = try snapshot(sandbox.root)

    let plan = scanner.scan(kind: .copy, sources: [src], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(record.trashed.count, 1)
    XCTAssertEqual(record.created.map(\.url.lastPathComponent), ["f.txt"])
    let size =
      try FileManager.default.attributesOfItem(atPath: dest.appendingPathComponent("f.txt").path)[
        .size] as? Int
    XCTAssertEqual(size, 3)

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(try snapshot(sandbox.root), before, "undo restores the exact prior state")
    let restored =
      try FileManager.default.attributesOfItem(atPath: dest.appendingPathComponent("f.txt").path)[
        .size] as? Int
    XCTAssertEqual(restored, 9)

    try stack.redo(using: ops)
    let again =
      try FileManager.default.attributesOfItem(atPath: dest.appendingPathComponent("f.txt").path)[
        .size] as? Int
    XCTAssertEqual(again, 3, "redo trashes the restored original first, then re-applies the copy")
  }

  /// A/B/B into A, where the B already there is the moved folder's own
  /// parent: replacing it would put the folder being moved into the Trash
  /// with it. Nothing is trashed, nothing moves, the clash is reported.
  func testReplaceNeverTrashesTheFolderHoldingTheSource() async throws {
    let a = try sandbox.dir("A")
    let outer = try sandbox.dir("B", in: a)
    let inner = try sandbox.dir("B", in: outer)
    try sandbox.file("photo.jpg", bytes: 3, in: inner)
    let before = try snapshot(sandbox.root)

    for kind in [OperationKind.move, .copy] {
      let plan = scanner.scan(kind: kind, sources: [inner], destination: a)
      let conflict = try XCTUnwrap(plan.conflicts.first, "\(kind)")
      let record = try await run(plan, [conflict.id: .replace])
      XCTAssertEqual(record.trashed, [], "\(kind): nothing goes to the Trash")
      XCTAssertEqual(record.failures.map(\.source), [inner], "\(kind): the clash is reported")
      XCTAssertEqual(try snapshot(sandbox.root), before, "\(kind): nothing moved")
    }
  }

  /// The same clash with a symbolic link as the inner "B": the link lies in
  /// the folder that would be trashed, wherever it leads.
  func testReplaceNeverTrashesTheFolderHoldingALink() async throws {
    let a = try sandbox.dir("A")
    let outer = try sandbox.dir("B", in: a)
    try sandbox.file("photo.jpg", bytes: 3, in: outer)
    let link = outer.appendingPathComponent("B")
    let targets = [
      "a folder elsewhere": try sandbox.dir("elsewhere"),
      "a file elsewhere": try sandbox.file("file.txt", bytes: 1),
      "nothing": sandbox.root.appendingPathComponent("missing"),
    ]

    for (name, target) in targets {
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
      let before = try snapshot(sandbox.root)
      for kind in [OperationKind.move, .copy] {
        let plan = scanner.scan(kind: kind, sources: [link], destination: a)
        let conflict = try XCTUnwrap(plan.conflicts.first, "\(kind), a link to \(name)")
        XCTAssertTrue(conflict.existingHoldsSource, "\(kind), a link to \(name)")
        let record = try await run(plan, [conflict.id: .replace])
        XCTAssertEqual(record.trashed, [], "\(kind), a link to \(name)")
        XCTAssertEqual(record.failures.map(\.source), [link], "\(kind), a link to \(name)")
        XCTAssertEqual(try snapshot(sandbox.root), before, "\(kind), a link to \(name)")
      }
      try FileManager.default.removeItem(at: link)
    }
  }

  /// Merging A/B/B into A/B: an inner FILE named "B" lands on the folder
  /// being merged itself. Replace is for files meeting files; a file meeting
  /// a folder keeps both, so the merged folder is never trashed under it.
  func testMergeNeverTrashesTheFolderBeingMerged() async throws {
    let a = try sandbox.dir("A")
    let outer = try sandbox.dir("B", in: a)
    let inner = try sandbox.dir("B", in: outer)
    let sameName = try sandbox.file("B", bytes: 2, in: inner)
    try sandbox.file("photo.jpg", bytes: 3, in: inner)

    let plan = scanner.scan(kind: .move, sources: [inner], destination: a)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .replace)
    XCTAssertEqual(record.trashed, [], "nothing at the destination is replaced")
    XCTAssertTrue(sandbox.exists(outer.appendingPathComponent("photo.jpg")), "the rest merges")
    XCTAssertTrue(sandbox.exists(outer.appendingPathComponent("B 2")), "the file keeps both")
    XCTAssertFalse(sandbox.exists(sameName))
    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(record.emptiedSources.count, 1, "the emptied inner B is the only shell removed")
  }

  /// Two chosen items of one name, one of them in the destination already
  /// (search results list both): the arriving one lands beside it, whichever
  /// comes first. Offered as a clash, Replace would trash an item chosen for
  /// the same transfer.
  func testAnItemOfTheSameTransferIsNeverOfferedForReplacing() async throws {
    let names = try sandbox.isCaseInsensitive() ? ["B", "b"] : ["B", "B"]
    var round = 0
    for kind in [OperationKind.move, .copy] {
      for arrivingFirst in [true, false] {
        round += 1
        let dest = try sandbox.dir("dest \(round)")
        let staying = try sandbox.file(names[0], bytes: 2, in: dest)
        let elsewhere = try sandbox.dir("elsewhere \(round)")
        let arriving = try sandbox.file(names[1], bytes: 5, in: elsewhere)
        let sources = arrivingFirst ? [arriving, staying] : [staying, arriving]
        let label = "\(kind), the arriving item first: \(arrivingFirst)"

        let plan = scanner.scan(kind: kind, sources: sources, destination: dest)
        XCTAssertEqual(plan.conflicts.count, 0, label)
        let record = try await run(plan)
        XCTAssertEqual(record.trashed, [], label)
        XCTAssertEqual(record.failures, [], label)
        // A copy also duplicates the item that was there.
        XCTAssertEqual(try sizes(in: dest), kind == .move ? [2, 5] : [2, 2, 5], label)
        XCTAssertEqual(try sizes(in: elsewhere), kind == .move ? [] : [5], label)
      }
    }
  }

  /// A folder merged out of a package into the folder above it, holding a
  /// file named like the package: the policy for inner clashes must not
  /// replace the package, which holds the folder being merged.
  func testMergeNeverTrashesThePackageHoldingTheFolder() async throws {
    let a = try sandbox.dir("A")
    let outer = try sandbox.dir("B", in: a)
    let package = try sandbox.dir("Tool.app", in: outer)
    guard (try package.resourceValues(forKeys: [.isPackageKey])).isPackage == true else {
      throw XCTSkip("the system does not treat an empty .app folder as a package here")
    }
    let inner = try sandbox.dir("B", in: package)
    try sandbox.file("Tool.app", bytes: 2, in: inner)
    try sandbox.file("photo.jpg", bytes: 3, in: inner)

    let plan = scanner.scan(kind: .move, sources: [inner], destination: a)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .replace)
    XCTAssertEqual(record.trashed, [], "the package is not replaced")
    XCTAssertEqual(record.failures, [])
    XCTAssertTrue(sandbox.exists(package), "the package stays")
    XCTAssertTrue(sandbox.exists(outer.appendingPathComponent("photo.jpg")), "the rest merges")
    XCTAssertTrue(sandbox.exists(outer.appendingPathComponent("Tool 2.app")), "the file keeps both")
  }

  /// "Replace" is about what was in the folder before. Two arriving items
  /// that want one name are both kept, also inside a folder the first one
  /// brought: otherwise one of them would land in the Trash with no word.
  func testReplaceInAMergeNeverTakesWhatTheSameRunBrought() async throws {
    for kind in [OperationKind.copy, .move] {
      let base = try sandbox.dir("\(kind)")
      let dest = try sandbox.dir("dest", in: base)
      let docs = try sandbox.dir("Docs", in: dest)
      try sandbox.file("a.txt", bytes: 1, in: docs)
      var sources: [URL] = []
      for index in 0..<2 {
        let source = try sandbox.dir("Docs", in: try sandbox.dir("from\(index)", in: base))
        try sandbox.file("a.txt", bytes: 10 + index, in: source)
        try sandbox.file("b.txt", bytes: 20 + index, in: source)
        try sandbox.file("c.txt", bytes: 30 + index, in: try sandbox.dir("new", in: source))
        sources.append(source)
      }
      // Two folders that merge into one, as "Docs" and "docs" from a volume
      // that tells case apart; the scan gives equal names a number, so the
      // plan is put together from two scans.
      let conflicts = sources.flatMap {
        scanner.scan(kind: kind, sources: [$0], destination: dest).conflicts
      }
      XCTAssertEqual(conflicts.count, 2)
      let plan = scanner.scan(kind: kind, sources: sources, destination: dest)
        .replacing(conflicts)
      let answers = Dictionary(uniqueKeysWithValues: conflicts.map { ($0.id, Resolution.merge) })
      let record = try await run(plan, answers, mergePolicy: .replace)
      XCTAssertEqual(record.failures, [], "\(kind)")
      XCTAssertEqual(record.trashed.count, 1, "\(kind): only the file that was there before")
      XCTAssertEqual(
        try sizes(in: docs).filter { (10..<30).contains($0) }, [10, 11, 20, 21], "\(kind)")
      XCTAssertEqual(try sizes(in: docs.appendingPathComponent("new")), [30, 31], "\(kind)")
    }
  }

  /// A second Replace over a file that was there before still replaces it.
  func testReplaceInAMergeStillReplacesWhatWasThere() async throws {
    let dest = try sandbox.dir("dest")
    let docs = try sandbox.dir("Docs", in: dest)
    let source = try sandbox.dir("Docs", in: try sandbox.dir("from"))
    for name in ["a.txt", "b.txt", "c.txt"] {
      try sandbox.file(name, bytes: 0, in: docs)
      try sandbox.file(name, bytes: 5, in: source)
    }
    let plan = scanner.scan(kind: .copy, sources: [source], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .replace)
    XCTAssertEqual(record.trashed.count, 3)
    XCTAssertEqual(try sizes(in: docs), [5, 5, 5])
  }

  /// The sizes of a folder's entries, smallest first.
  private func sizes(in folder: URL) throws -> [Int] {
    try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.fileSizeKey]
    ).map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }.sorted()
  }

  func testKeepBothAndSkipResolutions() async throws {
    let dest = try sandbox.dir("dest")
    let a = try sandbox.file("a.txt", bytes: 1)
    let b = try sandbox.file("b.txt", bytes: 1)
    try sandbox.file("a.txt", in: dest)
    try sandbox.file("b.txt", in: dest)
    let plan = scanner.scan(kind: .copy, sources: [a, b], destination: dest)
    let ids = Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.name, $0.id) })
    let record = try await run(plan, [ids["a.txt"]!: .keepBoth, ids["b.txt"]!: .skip])
    XCTAssertEqual(record.created.map(\.url.lastPathComponent), ["a 2.txt"])
    XCTAssertEqual(record.skipped.map(\.lastPathComponent), ["b.txt"])
  }

  func testMergeHonorsMergePolicyForInnerClashes() async throws {
    let dest = try sandbox.dir("dest")
    let srcFolder = try sandbox.dir("Photos")
    try sandbox.file("new.jpg", bytes: 1, in: srcFolder)
    try sandbox.file("same.jpg", bytes: 2, in: srcFolder)
    let nested = try sandbox.dir("Nested", in: srcFolder)
    try sandbox.file("deep.jpg", bytes: 2, in: nested)
    let dstFolder = try sandbox.dir("Photos", in: dest)
    try sandbox.file("same.jpg", bytes: 9, in: dstFolder)
    let dstNested = try sandbox.dir("Nested", in: dstFolder)
    try sandbox.file("deep.jpg", bytes: 9, in: dstNested)

    let plan = scanner.scan(kind: .copy, sources: [srcFolder], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    XCTAssertTrue(conflict.bothDirectories)

    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .keepBoth)
    XCTAssertEqual(
      try snapshot(dstFolder),
      [
        "Nested", "Nested/deep 2.jpg", "Nested/deep.jpg",
        "new.jpg", "same 2.jpg", "same.jpg",
      ])
    XCTAssertTrue(record.trashed.isEmpty)

    let plan2 = scanner.scan(kind: .copy, sources: [srcFolder], destination: dest)
    let c2 = try XCTUnwrap(plan2.conflicts.first)
    let record2 = try await run(plan2, [c2.id: .merge], mergePolicy: .skip)
    XCTAssertEqual(
      record2.skipped.map(\.lastPathComponent).sorted(), ["deep.jpg", "new.jpg", "same.jpg"])

    let plan3 = scanner.scan(kind: .copy, sources: [srcFolder], destination: dest)
    let c3 = try XCTUnwrap(plan3.conflicts.first)
    let record3 = try await run(plan3, [c3.id: .merge], mergePolicy: .replace)
    XCTAssertEqual(record3.trashed.count, 3, "same, deep and new replaced")
    let size =
      try FileManager.default.attributesOfItem(
        atPath: dstFolder.appendingPathComponent("same.jpg").path)[.size] as? Int
    XCTAssertEqual(size, 2)
  }

  func testMergeRejectsMergeAsInnerPolicy() async throws {
    let plan = scanner.scan(kind: .copy, sources: [], destination: sandbox.root)
    do {
      _ = try await run(plan, mergePolicy: .merge)
      XCTFail("expected invalidMergePolicy")
    } catch {
      XCTAssertEqual(error as? OperationEngineError, .invalidMergePolicy)
    }
  }

  func testMoveMergeRemovesEmptiedSourceAndUndoRestores() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.dir("Docs")
    try sandbox.file("a.txt", bytes: 1, in: src)
    try sandbox.dir("Docs", in: dest)
    let before = try snapshot(sandbox.root)

    let plan = scanner.scan(kind: .move, sources: [src], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .skip)
    XCTAssertEqual(record.moved.map(\.to.lastPathComponent), ["a.txt"])
    XCTAssertEqual(
      record.emptiedSources.map(\.url.lastPathComponent), ["Docs"],
      "emptied source shell removed")
    XCTAssertFalse(sandbox.exists(src))
    let afterMerge = try snapshot(sandbox.root)

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(
      try snapshot(sandbox.root), before, "undo restores shell first, then moves children back")

    try stack.redo(using: ops)
    XCTAssertEqual(try snapshot(sandbox.root), afterMerge, "redo replays merge in forward order")
  }

  func testCancellationReturnsPartialRecordAndUndoCleansUp() async throws {
    let dest = try sandbox.dir("dest")
    var sources: [URL] = []
    for i in 0..<5 { sources.append(try sandbox.file("f\(i).txt", bytes: 1)) }
    let before = try snapshot(dest)
    let plan = scanner.scan(kind: .copy, sources: sources, destination: dest)

    let task = Task {
      try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { progress in
        if progress.done >= 2 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    let record = try await task.value
    XCTAssertTrue(record.cancelled)
    XCTAssertEqual(record.created.count, 2)

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(
      try snapshot(dest), before, "undo of a cancelled copy removes the partial copies")
  }

  func testCompositeOrderAndMoveIntoDescendantMutatesNothing() async throws {
    var record = CompletedRecord(kind: .copy)
    record.didTrash([
      TrashRecord(original: URL(fileURLWithPath: "/x/old"), trashed: URL(fileURLWithPath: "/t/old"))
    ])
    record.didCreate(CreatedRecord(url: URL(fileURLWithPath: "/x/new"), fingerprint: nil))
    guard case .composite(let title, let parts)? = record.undoOperation else {
      return XCTFail("expected composite")
    }
    XCTAssertEqual(title, "Copy")
    XCTAssertEqual(parts.count, 2)
    if case .trash = parts[0] {
    } else {
      XCTFail("trash must be stored first so it is restored LAST")
    }

    let folder = try sandbox.dir("A")
    let sub = try sandbox.dir("sub", in: folder)
    try sandbox.file("f", in: folder)
    let before = try snapshot(sandbox.root)
    let plan = scanner.scan(kind: .move, sources: [folder], destination: sub)
    XCTAssertEqual(plan.rejected.count, 1)
    let result = try await run(plan)
    XCTAssertTrue(result.journal.isEmpty)
    XCTAssertEqual(try snapshot(sandbox.root), before)
  }

  func testTwoSourcesWithOneNameBothArrive() async throws {
    let a = try sandbox.dir("a")
    let b = try sandbox.dir("b")
    let dest = try sandbox.dir("dest")
    try Data("first".utf8).write(to: a.appendingPathComponent("x.txt"))
    try Data("second".utf8).write(to: b.appendingPathComponent("x.txt"))
    let plan = scanner.scan(
      kind: .copy, sources: [a.appendingPathComponent("x.txt"), b.appendingPathComponent("x.txt")],
      destination: dest)
    let record = try await run(plan)
    XCTAssertEqual(try snapshot(dest), ["x 2.txt", "x.txt"])
    XCTAssertEqual(
      try String(contentsOf: dest.appendingPathComponent("x.txt"), encoding: .utf8), "first")
    XCTAssertEqual(
      try String(contentsOf: dest.appendingPathComponent("x 2.txt"), encoding: .utf8), "second")
    XCTAssertEqual(record.created.count, 2)
    XCTAssertTrue(record.failures.isEmpty)
  }

  /// A copied folder keeps its own tags, mode and dates, at every depth:
  /// they are set after it was filled, which would otherwise move the dates.
  func testACopiedFolderKeepsItsTagsModeAndDates() async throws {
    let album = try sandbox.dir("Album")
    let inner = try sandbox.dir("inner", in: album)
    try sandbox.file("a.jpg", bytes: 3, in: inner)
    let old = Date(timeIntervalSince1970: 1_000_000_000)
    for folder in [album, inner] {
      XCTAssertEqual(
        setxattr(folder.path, "com.apple.metadata:_kMDItemUserTags", "tag", 3, 0, 0), 0)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o700, .modificationDate: old], ofItemAtPath: folder.path)
    }
    let dest = try sandbox.dir("dest")
    let plan = scanner.scan(kind: .copy, sources: [album], destination: dest)
    let record = try await run(plan)
    XCTAssertTrue(record.failures.isEmpty, "\(record.failures)")

    for path in ["Album", "Album/inner"] {
      let copy = dest.appendingPathComponent(path)
      let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
      XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700, path)
      XCTAssertEqual(attributes[.modificationDate] as? Date, old, path)
      XCTAssertEqual(
        getxattr(copy.path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0), 3, path)
    }
  }

  /// A read-only folder is filled first and made read-only last.
  func testAReadOnlyFolderCopiesWithItsContents() async throws {
    let sealed = try sandbox.dir("Sealed")
    try sandbox.file("inside.txt", bytes: 2, in: sealed)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealed.path)
    defer { unlockFolders(under: sandbox.root) }
    let dest = try sandbox.dir("dest")
    let record = try await run(scanner.scan(kind: .copy, sources: [sealed], destination: dest))
    XCTAssertTrue(record.failures.isEmpty, "\(record.failures)")
    let copy = dest.appendingPathComponent("Sealed")
    XCTAssertTrue(sandbox.exists(copy.appendingPathComponent("inside.txt")))
    let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions]
    XCTAssertEqual(mode as? Int, 0o555)
  }

  private func unlockFolders(under root: URL) {
    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    else {
      return
    }
    for case let url as URL in walk { chmod(url.path, 0o755) }
  }
}
