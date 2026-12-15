import XCTest

/// A move to another volume copies and then removes the original, entry by
/// entry: whatever another app changed in the original during the copy
/// stays there. The plans say "another volume", so the temp folder serves.
final class OperationEngineCrossVolumeTests: XCTestCase {
  var sandbox: Sandbox!
  let engine = OperationEngine()
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func movePlan(_ source: URL, into dest: URL, items: Int) -> OperationPlan {
    OperationPlan(
      kind: .move, destination: dest,
      steps: [
        TransferStep(
          source: source, destination: dest.appendingPathComponent(source.lastPathComponent),
          isDirectory: true, sameVolume: false, autoKeepBoth: false)
      ],
      conflicts: [], rejected: [], totalItems: items)
  }

  /// Runs the move; `meanwhile` runs once, as soon as `trigger` was copied
  /// (the folder has been listed by then), as another app would.
  private func move(
    _ source: URL, into dest: URL, items: Int, once trigger: URL,
    meanwhile: @escaping @Sendable () throws -> Void
  ) async throws -> CompletedRecord {
    let fired = LockedList<Bool>()
    return try await engine.execute(
      plan: movePlan(source, into: dest, items: items), resolutions: [:], mergePolicy: .skip
    ) { _ in
      guard fired.items.isEmpty, FileManager.default.fileExists(atPath: trigger.path) else {
        return
      }
      fired.append(true)
      do {
        try meanwhile()
      } catch {
        XCTFail("the change meanwhile failed: \(error)")
      }
    }
  }

  private func album() throws -> URL {
    let album = try sandbox.dir("Album")
    try sandbox.file("a.txt", bytes: 3, in: album)
    try sandbox.file("b.txt", bytes: 4, in: try sandbox.dir("inner", in: album))
    return album
  }

  private func reasons(_ record: CompletedRecord) -> String {
    record.failures.map(\.reason).joined(separator: " | ")
  }

  func testAFileEditedDuringTheMoveStaysWithItsFolder() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let edited = album.appendingPathComponent("a.txt")
    let record = try await move(
      album, into: dest, items: 4, once: dest.appendingPathComponent("Album/a.txt")
    ) {
      try Data("saved by an editor".utf8).write(to: edited)
    }
    XCTAssertEqual(try String(contentsOf: edited, encoding: .utf8), "saved by an editor")
    XCTAssertFalse(sandbox.exists(album.appendingPathComponent("inner")), "the rest went")
    XCTAssertTrue(sandbox.exists(dest.appendingPathComponent("Album/inner/b.txt")))
    XCTAssertTrue(reasons(record).contains("changed during the move"), reasons(record))
    XCTAssertEqual(record.moved.map(\.from), [album], "the whole copy is the moved item")
  }

  func testAFileAddedDuringTheMoveIsNotRemoved() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let added = album.appendingPathComponent("inner/new.txt")
    let record = try await move(
      album, into: dest, items: 4, once: dest.appendingPathComponent("Album/inner/b.txt")
    ) {
      try Data("downloaded".utf8).write(to: added)
    }
    XCTAssertTrue(sandbox.exists(added), "it was never copied, so it is never removed")
    XCTAssertFalse(sandbox.exists(album.appendingPathComponent("a.txt")))
    XCTAssertFalse(sandbox.exists(album.appendingPathComponent("inner/b.txt")))
    XCTAssertTrue(reasons(record).contains("changed during the move"), reasons(record))
  }

  /// A file whose place a folder took is not that file: the folder and what
  /// it holds are someone else's, and only `unlink` is ever tried.
  func testAFileReplacedByAFolderIsLeftAlone() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let swapped = album.appendingPathComponent("a.txt")
    let sandbox = self.sandbox!
    _ = try await move(
      album, into: dest, items: 4, once: dest.appendingPathComponent("Album/a.txt")
    ) {
      try FileManager.default.removeItem(at: swapped)
      try sandbox.file("theirs.txt", bytes: 2, in: try sandbox.dir("a.txt", in: album))
    }
    XCTAssertTrue(sandbox.exists(swapped.appendingPathComponent("theirs.txt")))
  }

  /// Bookkeeping the system drops into a folder while it is moved does not
  /// keep the folder in place.
  func testADSStoreWrittenMeanwhileDoesNotKeepTheFolder() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let sandbox = self.sandbox!
    let record = try await move(
      album, into: dest, items: 4, once: dest.appendingPathComponent("Album/inner/b.txt")
    ) {
      try sandbox.file(".DS_Store", bytes: 6, in: album)
    }
    XCTAssertTrue(record.failures.isEmpty, reasons(record))
    XCTAssertFalse(sandbox.exists(album))
  }

  /// A package is copied in one call: a file edited inside it after that
  /// call stays, the rest of the package goes.
  func testAFileEditedInsideAPackageStays() async throws {
    let album = try sandbox.dir("Album")
    let contents = try sandbox.dir("Contents", in: try sandbox.dir("Tool.app", in: album))
    try sandbox.file("main", bytes: 5, in: contents)
    let settings = try sandbox.file("settings.plist", bytes: 2, in: contents)
    let dest = try sandbox.dir("dest")
    let record = try await move(
      album, into: dest, items: 2, once: dest.appendingPathComponent("Album/Tool.app")
    ) {
      try Data("edited".utf8).write(to: settings)
    }
    XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "edited")
    XCTAssertFalse(sandbox.exists(contents.appendingPathComponent("main")))
    XCTAssertTrue(
      sandbox.exists(dest.appendingPathComponent("Album/Tool.app/Contents/settings.plist")))
    XCTAssertTrue(reasons(record).contains("changed during the move"), reasons(record))
  }

  /// A disk can fail quietly: a copy that came out short, or is gone,
  /// keeps its original, and the report says how many stayed.
  func testAFileWhoseCopyDoesNotMatchStaysInTheOriginalPlace() async throws {
    let album = try album()
    let dest = try sandbox.dir("dest")
    let copied = dest.appendingPathComponent("Album/inner/b.txt")
    let record = try await move(album, into: dest, items: 4, once: copied) {
      try Data("x".utf8).write(to: copied)
    }
    XCTAssertTrue(sandbox.exists(album.appendingPathComponent("inner/b.txt")), "kept")
    XCTAssertFalse(sandbox.exists(album.appendingPathComponent("a.txt")), "the rest went")
    XCTAssertTrue(reasons(record).contains("doesn’t match"), reasons(record))
    XCTAssertEqual(record.moved.map(\.from), [album])
  }

  /// One Undo then puts the folder back where it was.
  func testAMoveWithNothingChangedRemovesTheWholeOriginalAndReportsNothing() async throws {
    let album = try album()
    try FileManager.default.createSymbolicLink(
      at: album.appendingPathComponent("link"), withDestinationURL: sandbox.root)
    let dest = try sandbox.dir("dest")
    let record = try await engine.execute(
      plan: movePlan(album, into: dest, items: 5), resolutions: [:], mergePolicy: .skip
    ) { _ in }
    XCTAssertTrue(record.failures.isEmpty, reasons(record))
    XCTAssertFalse(sandbox.exists(album))
    XCTAssertTrue(sandbox.exists(sandbox.root), "a link inside is removed, never followed")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: dest.appendingPathComponent("Album/link").path), sandbox.root.path)
    XCTAssertEqual(record.moved.map(\.from), [album])

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertTrue(sandbox.exists(album.appendingPathComponent("inner/b.txt")))
    XCTAssertFalse(sandbox.exists(dest.appendingPathComponent("Album")))
  }

  /// A cross-volume move copies, then removes the original. When that removal
  /// fails halfway (a folder inside that cannot be emptied), the complete copy
  /// is the moved item — Undo brings it back beside the remains under a
  /// keep-both name, never trashes it as "a copy" — and the failure is reported.
  func testCrossVolumeMoveWhoseOriginalCannotBeRemovedKeepsTheCopyAsMoved() async throws {
    let album = try sandbox.dir("Album")
    let locked = try sandbox.dir("locked", in: album)
    try sandbox.file("photo.jpg", bytes: 3, in: locked)
    try sandbox.file("notes.txt", bytes: 2, in: album)
    let dest = try sandbox.dir("dest")
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    defer { unlockFolders(under: sandbox.root) }
    let target = dest.appendingPathComponent("Album", isDirectory: true)
    let plan = OperationPlan(
      kind: .move, destination: dest,
      steps: [
        TransferStep(
          source: album, destination: target, isDirectory: true, sameVolume: false,
          autoKeepBoth: false)
      ],
      conflicts: [], rejected: [], totalItems: 4)
    let record = try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { _ in }
    XCTAssertEqual(record.moved.map(\.to.lastPathComponent), ["Album"])
    XCTAssertTrue(record.created.isEmpty, "the copy is the moved item, not a copy Undo may trash")
    XCTAssertEqual(record.failures.count, 1)
    XCTAssertTrue(
      record.failures[0].reason.contains("could not be removed"), record.failures[0].reason)
    XCTAssertTrue(sandbox.exists(target.appendingPathComponent("locked/photo.jpg")))
    XCTAssertTrue(
      sandbox.exists(locked.appendingPathComponent("photo.jpg")), "what could not go stays")

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(target))
    XCTAssertTrue(
      sandbox.exists(sandbox.root.appendingPathComponent("Album 2/notes.txt")),
      "Undo brings the copy back beside the remains under a keep-both name")
  }

  /// Cancel in the middle of the copy: the original is never touched, and
  /// Undo removes the partial copy.
  func testACancelledCrossVolumeMoveLeavesTheOriginalWhole() async throws {
    let album = try sandbox.dir("Album")
    for index in 0..<6 { try sandbox.file("f\(index).txt", bytes: 1, in: album) }
    let dest = try sandbox.dir("dest")
    let before = treeSnapshot(album)
    let plan = movePlan(album, into: dest, items: 7)
    let task = Task {
      try await engine.execute(plan: plan, resolutions: [:], mergePolicy: .skip) { progress in
        if progress.done >= 3 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    let record = try await task.value
    XCTAssertTrue(record.cancelled)
    XCTAssertTrue(record.moved.isEmpty, "nothing counts as moved")
    XCTAssertEqual(treeSnapshot(album), before, "the original is untouched")

    var stack = UndoStack()
    stack.push(try XCTUnwrap(record.undoOperation))
    try stack.undo(using: ops)
    XCTAssertFalse(sandbox.exists(dest.appendingPathComponent("Album")), "the partial copy goes")
  }

  /// The sandbox cannot be removed while a folder in it is read-only.
  private func unlockFolders(under root: URL) {
    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    else { return }
    for case let url as URL in walk { chmod(url.path, 0o755) }
  }
}
