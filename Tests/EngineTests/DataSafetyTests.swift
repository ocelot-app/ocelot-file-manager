import XCTest

/// The data-safety invariant of every operation: after it, each item that
/// existed is at its old place, at its recorded new place, or in a recorded
/// Trash record; nothing is destroyed that the user did not see and choose;
/// Undo returns the tree to exactly what it was.
final class DataSafetyTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func run(
    _ plan: OperationPlan, _ resolutions: [Conflict.ID: Resolution] = [:],
    mergePolicy: Resolution = .skip
  ) async throws -> CompletedRecord {
    let record = try await engine.execute(
      plan: plan, resolutions: resolutions, mergePolicy: mergePolicy
    ) { _ in }
    return record
  }

  // MARK: Merge leaves skipped and failed items where they were

  /// A merge-move empties the source and removes the shell; a child that was
  /// skipped (a clash, policy Skip) is still in that shell. Hidden names are
  /// not an exception: a skipped `.gitignore` must not go with it.
  func testMergeMoveKeepsTheSourceWhenASkippedHiddenFileRemains() async throws {
    let src = try sandbox.dir("src")
    let album = try sandbox.dir("Album", in: src)
    try sandbox.file("photos", in: album)
    try sandbox.file(".gitignore", bytes: 2, in: album)
    let dest = try sandbox.dir("dest")
    try sandbox.file(".gitignore", bytes: 5, in: try sandbox.dir("Album", in: dest))

    let plan = scanner.scan(kind: .move, sources: [album], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .skip)
    XCTAssertTrue(sandbox.exists(dest.appendingPathComponent("Album/photos")), "merged")
    XCTAssertEqual(record.emptiedSources, [], "a skipped item is still inside")
    XCTAssertEqual(record.trashedSources, [])
    XCTAssertTrue(sandbox.exists(album.appendingPathComponent(".gitignore")), "skipped = untouched")
  }

  /// `.DS_Store` alone is noise: the emptied shell is removed.
  func testMergeMoveRemovesAShellThatHoldsOnlyDesktopServicesNoise() async throws {
    let src = try sandbox.dir("src")
    let album = try sandbox.dir("Album", in: src)
    try sandbox.file("photos", in: album)
    try sandbox.file(".DS_Store", bytes: 1, in: album)
    let dest = try sandbox.dir("dest")
    try sandbox.dir("Album", in: dest)

    let plan = scanner.scan(kind: .move, sources: [album], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .skip)
    XCTAssertEqual(record.emptiedSources.count, 1)
    XCTAssertEqual(record.trashedSources, [])
    XCTAssertFalse(sandbox.exists(album))
  }

  // MARK: The plan is a snapshot; Replace destroys only what the user saw

  /// Between the scan (the sheet) and the run, the item at the destination
  /// was swapped for another one. Replace must not trash the newcomer.
  func testReplaceRefusesADestinationThatChangedSinceThePlan() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("f.txt", bytes: 3)
    let existing = try sandbox.file("f.txt", bytes: 9, in: dest)
    let plan = scanner.scan(kind: .copy, sources: [src], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)

    try FileManager.default.removeItem(at: existing)
    try sandbox.file("f.txt", bytes: 20, in: dest)  // a different file, same name
    let record = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(record.trashed, [], "the newcomer was never shown in the sheet")
    XCTAssertEqual(record.failures.map(\.source), [src])
    let size =
      try FileManager.default.attributesOfItem(atPath: dest.appendingPathComponent("f.txt").path)[
        .size] as? Int
    XCTAssertEqual(size, 20, "the newcomer is untouched")
  }

  /// The same destination, rewritten in place (same inode, new content) after
  /// the sheet showed it: also not what the user chose to replace.
  func testReplaceRefusesADestinationRewrittenSinceThePlan() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("f.txt", bytes: 3)
    let existing = try sandbox.file("f.txt", bytes: 9, in: dest)
    let plan = scanner.scan(kind: .move, sources: [src], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)

    try Data(repeating: 0x42, count: 9).write(to: existing)  // same size, newer content
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: existing.path)
    let record = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(record.trashed, [])
    XCTAssertTrue(sandbox.exists(src), "the move did not happen either")
  }

  /// The item the sheet showed was deleted before the run: there is nothing
  /// left to replace, and the choice was made about an item that is gone.
  /// Refused and reported; the source stays where it is.
  func testReplaceRefusesADestinationDeletedSinceThePlan() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("f.txt", bytes: 3)
    let existing = try sandbox.file("f.txt", bytes: 9, in: dest)
    let plan = scanner.scan(kind: .move, sources: [src], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)

    try FileManager.default.removeItem(at: existing)
    let record = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(record.trashed, [])
    XCTAssertEqual(record.failures.map(\.source), [src])
    XCTAssertTrue(sandbox.exists(src), "nothing moved")
    XCTAssertFalse(sandbox.exists(existing))
  }

  /// An unchanged destination replaces as before.
  func testReplaceProceedsWhenTheDestinationIsAsPlanned() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("f.txt", bytes: 3)
    try sandbox.file("f.txt", bytes: 9, in: dest)
    let plan = scanner.scan(kind: .move, sources: [src], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(record.trashed.count, 1)
    XCTAssertEqual(record.moved.count, 1)
  }

  /// Inside a merge the user never saw the inner items, so the policy applies
  /// to what the run finds — but "Replace files that exist in both" never
  /// trashes a FOLDER to make room for a file, nor a file for a folder.
  func testMergeReplaceKeepsBothWhenAFileMeetsAFolder() async throws {
    let src = try sandbox.dir("src")
    let album = try sandbox.dir("Album", in: src)
    try sandbox.file("notes", bytes: 3, in: album)
    try sandbox.file("x", in: try sandbox.dir("2024", in: album))
    let dest = try sandbox.dir("dest")
    let existingAlbum = try sandbox.dir("Album", in: dest)
    try sandbox.file("y", in: try sandbox.dir("notes", in: existingAlbum))
    try sandbox.file("2024", bytes: 1, in: existingAlbum)

    let plan = scanner.scan(kind: .move, sources: [album], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .merge], mergePolicy: .replace)
    XCTAssertEqual(record.trashed, [], "nothing in the destination is trashed")
    XCTAssertTrue(sandbox.exists(existingAlbum.appendingPathComponent("notes 2")), "file kept both")
    XCTAssertTrue(
      sandbox.exists(existingAlbum.appendingPathComponent("2024 2/x")), "folder kept both")
    XCTAssertTrue(sandbox.exists(existingAlbum.appendingPathComponent("notes/y")))
    XCTAssertEqual(record.failures, [])
  }

  func testFingerprintTellsARewriteAndAReplacementApart() throws {
    let file = try sandbox.file("f.txt", bytes: 3)
    let before = try XCTUnwrap(FSIdentity.Fingerprint.of(file))
    XCTAssertTrue(before.stillMatches(file))
    try Data(repeating: 0x42, count: 3).write(to: file)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
    XCTAssertFalse(before.stillMatches(file), "same inode, new content")
    try FileManager.default.removeItem(at: file)
    XCTAssertFalse(before.stillMatches(file), "gone")
    try sandbox.file("f.txt", bytes: 3)
    XCTAssertFalse(before.stillMatches(file), "another file with the old name")
    let folder = try sandbox.dir("d")
    let folderBefore = try XCTUnwrap(FSIdentity.Fingerprint.of(folder))
    try sandbox.file("child", in: folder)
    XCTAssertTrue(folderBefore.stillMatches(folder), "a folder is itself whatever it holds")
  }

  // MARK: Names that the volume treats as one

  /// `readme.txt` meeting `README.txt` on a case-insensitive volume is a
  /// clash like any other: Keep Both numbers the newcomer, Replace trashes
  /// the old one first. Nothing is ever written over.
  func testCaseOnlyNameClashIsAConflictNeverAnOverwrite() async throws {
    guard try sandbox.isCaseInsensitive() else { throw XCTSkip("case-sensitive volume") }
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("readme.txt", bytes: 3)
    let existing = try sandbox.file("README.txt", bytes: 9, in: dest)

    let keepBoth = scanner.scan(kind: .copy, sources: [src], destination: dest)
    let clash = try XCTUnwrap(keepBoth.conflicts.first, "a conflict, not a free step")
    XCTAssertEqual(keepBoth.steps, [])
    let kept = try await run(keepBoth, [clash.id: .keepBoth])
    XCTAssertEqual(kept.created.map(\.url.lastPathComponent), ["readme 2.txt"])
    XCTAssertEqual(try Data(contentsOf: existing).count, 9, "the old file is untouched")

    let replace = scanner.scan(kind: .move, sources: [src], destination: dest)
    let again = try XCTUnwrap(replace.conflicts.first)
    let replaced = try await run(replace, [again.id: .replace])
    XCTAssertEqual(replaced.trashed.count, 1, "the old file went to the Trash first")
    XCTAssertEqual(replaced.moved.count, 1)
    let names = try FileManager.default.contentsOfDirectory(atPath: dest.path).sorted()
    XCTAssertEqual(names.count, 2, "readme.txt (3 bytes) and readme 2.txt")

    var stack = UndoStack()
    stack.push(try XCTUnwrap(replaced.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: dest.path).sorted(),
      ["README.txt", "readme 2.txt"], "the old file comes back under its own spelling")
  }

  /// A folder and an item inside it, selected together (search results):
  /// the folder takes the item along; no failed second move.
  func testASourceInsideAnotherSourceTransfersWithIt() async throws {
    let dest = try sandbox.dir("dest")
    let folder = try sandbox.dir("Album")
    let inner = try sandbox.file("a.txt", bytes: 2, in: folder)
    let plan = scanner.scan(kind: .move, sources: [inner, folder], destination: dest)
    XCTAssertEqual(plan.steps.map(\.source), [folder.standardizedFileURL])
    let record = try await run(plan)
    XCTAssertEqual(record.failures, [])
    XCTAssertTrue(sandbox.exists(dest.appendingPathComponent("Album/a.txt")))
  }

  /// "café" typed precomposed and decomposed is one name on APFS: a clash,
  /// resolved with Keep Both, leaves both files intact.
  func testDecomposedAndPrecomposedNamesClashInsteadOfOverwriting() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.file("caf\u{E9}.txt", bytes: 3)
    let existing = try sandbox.file("cafe\u{301}.txt", bytes: 9, in: dest)
    guard FSIdentity.exists(dest.appendingPathComponent("caf\u{E9}.txt")) else {
      throw XCTSkip("this volume keeps the two spellings apart")
    }
    let plan = scanner.scan(kind: .copy, sources: [src], destination: dest)
    let clash = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [clash.id: .keepBoth])
    XCTAssertEqual(record.created.count, 1)
    XCTAssertEqual(try Data(contentsOf: existing).count, 9)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path).count, 2)
  }

  // MARK: Packages

  /// A package is one item: it never merges, Replace trashes it whole and
  /// Keep Both numbers it like a file.
  func testPackagesAreReplacedWholeAndNeverMerged() async throws {
    let dest = try sandbox.dir("dest")
    let src = try sandbox.dir("Tool.app")
    try sandbox.file("Info.plist", bytes: 2, in: try sandbox.dir("Contents", in: src))
    let existing = try sandbox.dir("Tool.app", in: dest)
    try sandbox.file("old", bytes: 1, in: existing)
    guard (try src.resourceValues(forKeys: [.isPackageKey])).isPackage == true else {
      throw XCTSkip("the system does not treat .app as a package here")
    }
    let plan = scanner.scan(kind: .move, sources: [src], destination: dest)
    let clash = try XCTUnwrap(plan.conflicts.first)
    XCTAssertFalse(clash.bothDirectories, "packages do not merge")
    let record = try await run(plan, [clash.id: .replace])
    XCTAssertEqual(record.trashed.map(\.original.path), [existing.standardizedFileURL.path])
    XCTAssertTrue(sandbox.exists(existing.appendingPathComponent("Contents/Info.plist")))
    XCTAssertFalse(sandbox.exists(existing.appendingPathComponent("old")))
  }

  // MARK: One item named twice

  /// Search results list a file under two groups; selecting both hands the
  /// scanner the same URL twice. It transfers once — not as a "name 2" copy.
  func testASourceListedTwiceTransfersOnce() async throws {
    let dest = try sandbox.dir("dest")
    let file = try sandbox.file("note.txt", bytes: 3)
    let copy = scanner.scan(kind: .copy, sources: [file, file], destination: dest)
    XCTAssertEqual(copy.steps.count, 1)
    let copied = try await run(copy)
    XCTAssertEqual(copied.created.map(\.url.lastPathComponent), ["note.txt"])
    XCTAssertEqual(copied.failures, [])

    let move = scanner.scan(kind: .move, sources: [file, file], destination: try sandbox.dir("d2"))
    let moved = try await run(move)
    XCTAssertEqual(moved.moved.count, 1)
    XCTAssertEqual(moved.failures, [], "the second mention is not a failed move of a gone file")
  }

  /// Two files with one name from different folders, into a folder that
  /// already holds that name, answered Replace: only the item the sheet
  /// showed goes to the Trash. The second arrival lands beside the first.
  func testTwoSourcesWithOneNameReplaceOnlyTheItemThatWasThere() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.file("x.txt", bytes: 9, in: dest)
    let first = try sandbox.file("x.txt", bytes: 1, in: try sandbox.dir("a"))
    let second = try sandbox.file("x.txt", bytes: 2, in: try sandbox.dir("b"))

    let plan = scanner.scan(kind: .move, sources: [first, second], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .replace])

    XCTAssertEqual(record.failures, [])
    XCTAssertEqual(record.trashed.map(\.original.path), [old.path])
    XCTAssertEqual(try size(of: dest.appendingPathComponent("x.txt")), 1)
    XCTAssertEqual(try size(of: dest.appendingPathComponent("x 2.txt")), 2)
    XCTAssertEqual(try size(of: try XCTUnwrap(record.trashed.first).trashed), 9)
  }

  private func size(of url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
  }

  // MARK: Replace where the item has no Trash

  /// Nothing happens before the user agrees to delete permanently: the
  /// Replace waits, both items stay. Run again with the answer, it replaces.
  func testReplaceWithoutATrashWaitsForTheAnswer() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.file("x.txt", bytes: 9, in: dest)
    let source = try sandbox.file("x.txt", bytes: 1, in: try sandbox.dir("a"))
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [old.path])
    let plan = scanner.scan(kind: .move, sources: [source], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)

    let first = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(first.failures, [])
    XCTAssertEqual(first.awaitingPermanentReplace, [conflict])
    XCTAssertEqual(try size(of: old), 9)
    XCTAssertTrue(sandbox.exists(source))

    let second = try await engine.execute(
      plan: plan.replacing(first.awaitingPermanentReplace), resolutions: [conflict.id: .replace],
      mergePolicy: .skip, replacesWithoutTrash: true
    ) { _ in }
    XCTAssertEqual(second.failures, [])
    XCTAssertEqual(second.trashed, [])
    XCTAssertEqual(try size(of: old), 1, "the arriving file took the place")
    XCTAssertFalse(sandbox.exists(source))
  }

  /// Minutes pass while the question is open: an item changed meanwhile is
  /// not the one the user agreed to delete.
  func testReplaceWithoutATrashRefusesAnItemChangedWhileAsked() async throws {
    let dest = try sandbox.dir("dest")
    let old = try sandbox.file("x.txt", bytes: 9, in: dest)
    let source = try sandbox.file("x.txt", bytes: 1, in: try sandbox.dir("a"))
    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [old.path])
    let plan = scanner.scan(kind: .copy, sources: [source], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let first = try await run(plan, [conflict.id: .replace])

    try Data("rewritten meanwhile".utf8).write(to: old)
    let second = try await engine.execute(
      plan: plan.replacing(first.awaitingPermanentReplace), resolutions: [conflict.id: .replace],
      mergePolicy: .skip, replacesWithoutTrash: true
    ) { _ in }
    XCTAssertEqual(second.failures.count, 1)
    XCTAssertEqual(
      try String(contentsOf: old, encoding: .utf8), "rewritten meanwhile", "left as it was")
  }

  // MARK: Undo order

  /// A file moved OUT of a folder in the same operation that replaces that
  /// folder: Undo must restore the folder before it can put the file back.
  func testUndoRestoresAReplacedFolderBeforeMovingItsFormerChildBack() async throws {
    let dest = try sandbox.dir("dest")
    let oldAlbum = try sandbox.dir("Album", in: dest)
    let photo = try sandbox.file("photo", bytes: 2, in: oldAlbum)
    let newAlbum = try sandbox.dir("Album", in: try sandbox.dir("elsewhere"))
    try sandbox.file("cover", bytes: 3, in: newAlbum)
    let before = try snapshot(sandbox.root)

    let plan = scanner.scan(kind: .move, sources: [photo, newAlbum], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await run(plan, [conflict.id: .replace])
    XCTAssertEqual(record.failures, [])
    XCTAssertTrue(sandbox.exists(dest.appendingPathComponent("photo")), "moved out first")
    XCTAssertTrue(sandbox.exists(oldAlbum.appendingPathComponent("cover")), "then replaced")

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(try snapshot(sandbox.root), before)
    try stack.redo(using: ops)
    XCTAssertTrue(sandbox.exists(dest.appendingPathComponent("photo")))
    XCTAssertTrue(sandbox.exists(oldAlbum.appendingPathComponent("cover")))
  }

  /// One operation where a file leaves a folder and Replace then trashes that
  /// folder, while the file replaces another: Undo must walk the steps in
  /// reverse — every item back under its own name, none as "name 2".
  func testUndoWalksTheStepsInReverse() async throws {
    let a = try sandbox.dir("a")
    let inner = try sandbox.dir("c", in: a)
    let leaving = try sandbox.file("d.txt", bytes: 2, in: inner)
    try sandbox.file("d.txt", bytes: 5, in: a)
    let replacement = try sandbox.dir("c", in: try sandbox.dir("elsewhere"))
    try sandbox.file("e.txt", bytes: 3, in: replacement)
    let before = try snapshot(sandbox.root)

    let plan = scanner.scan(kind: .move, sources: [leaving, replacement], destination: a)
    XCTAssertEqual(plan.conflicts.count, 2)
    let resolutions = Dictionary(
      uniqueKeysWithValues: plan.conflicts.map { ($0.id, Resolution.replace) })
    let record = try await run(plan, resolutions)
    XCTAssertEqual(record.failures, [])

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertEqual(try snapshot(sandbox.root), before)
  }

  /// A file chosen for a move is replaced at its path before its turn (a
  /// merge in the same operation, Replace inside): the file now there is not
  /// the one chosen, so it stays; the chosen one is in the Trash by record.
  func testASourceReplacedBeforeItsTurnIsNotTransferred() async throws {
    let dest = try sandbox.dir("dest")
    let album = try sandbox.dir("Album", in: dest)
    let chosen = try sandbox.file("note.txt", bytes: 2, in: album)
    let arriving = try sandbox.dir("Album", in: try sandbox.dir("elsewhere"))
    try sandbox.file("note.txt", bytes: 7, in: arriving)
    let moveOut = scanner.scan(kind: .move, sources: [chosen], destination: try sandbox.dir("out"))

    let merge = scanner.scan(kind: .move, sources: [arriving], destination: dest)
    let conflict = try XCTUnwrap(merge.conflicts.first)
    let merged = try await run(merge, [conflict.id: .merge], mergePolicy: .replace)
    XCTAssertEqual(merged.trashed.count, 1, "the chosen note went to the Trash")

    let record = try await run(moveOut)
    XCTAssertEqual(record.moved, [], "the note there now is not the one chosen")
    XCTAssertEqual(record.failures.map(\.source), [chosen.standardizedFileURL])
    XCTAssertEqual(try Data(contentsOf: chosen).count, 7, "the merged note stays in Album")
  }

  /// Sorted relative paths of everything under `root`.
  private func snapshot(_ root: URL) throws -> [String] { treeSnapshot(root) }
}
