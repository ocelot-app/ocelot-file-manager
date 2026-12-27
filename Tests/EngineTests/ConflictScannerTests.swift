import XCTest

final class ConflictScannerTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testThePlanKnowsWhetherAReplacedItemHasATrashToGoTo() throws {
    let dest = try sandbox.dir("dest")
    let clash = try sandbox.file("clash.txt", bytes: 2)
    let old = try sandbox.file("clash.txt", bytes: 9, in: dest)
    XCTAssertTrue(
      scanner.scan(kind: .copy, sources: [clash], destination: dest).replacedGoToTrash)

    FileOperations.trashLocation = .folderRefusing(sandbox.trash, refused: [old.path])
    XCTAssertFalse(
      scanner.scan(kind: .copy, sources: [clash], destination: dest).replacedGoToTrash)
  }

  func testStepsConflictsAndRejections() throws {
    let dest = try sandbox.dir("dest")
    let free = try sandbox.file("free.txt", bytes: 1)
    let clash = try sandbox.file("clash.txt", bytes: 2)
    try sandbox.file("clash.txt", bytes: 9, in: dest)
    let folder = try sandbox.dir("folder")
    try sandbox.dir("folder", in: dest)
    let inner = try sandbox.dir("inner", in: folder)

    let plan = scanner.scan(kind: .copy, sources: [free, clash, folder, inner], destination: inner)
    XCTAssertEqual(
      plan.rejected.map(\.source), [folder.standardizedFileURL],
      "folder → its own descendant is rejected; inner rides with folder, so it is not listed")

    let plan2 = scanner.scan(kind: .copy, sources: [free, clash, folder], destination: dest)
    XCTAssertEqual(plan2.steps.map(\.source.lastPathComponent), ["free.txt"])
    XCTAssertEqual(plan2.conflicts.map(\.name).sorted(), ["clash.txt", "folder"])
    let folderConflict = try XCTUnwrap(plan2.conflicts.first { $0.name == "folder" })
    XCTAssertTrue(folderConflict.bothDirectories)
    let fileConflict = try XCTUnwrap(plan2.conflicts.first { $0.name == "clash.txt" })
    XCTAssertFalse(fileConflict.bothDirectories)
    XCTAssertEqual(fileConflict.existingSize, 9)
    XCTAssertEqual(fileConflict.incomingSize, 2)
    XCTAssertTrue(plan2.rejected.isEmpty)
    XCTAssertEqual(plan2.totalItems, 1 + 1 + 2, "free + clash + (folder + inner)")
  }

  /// The sheet shows each side as it is: a folder already there stays a
  /// folder when a file of that name arrives, and the other way round.
  func testAConflictKnowsWhichSideIsAFolder() throws {
    let dest = try sandbox.dir("dest")
    try sandbox.dir("report", in: dest)
    try sandbox.file("notes", bytes: 3, in: dest)
    let file = try sandbox.file("report", bytes: 2)
    let folder = try sandbox.dir("notes")

    let plan = scanner.scan(kind: .copy, sources: [file, folder], destination: dest)
    let fileOnFolder = try XCTUnwrap(plan.conflicts.first { $0.name == "report" })
    XCTAssertTrue(fileOnFolder.existingIsDirectory)
    XCTAssertFalse(fileOnFolder.incomingIsDirectory)
    XCTAssertFalse(fileOnFolder.bothDirectories, "a file cannot be merged into a folder")
    let folderOnFile = try XCTUnwrap(plan.conflicts.first { $0.name == "notes" })
    XCTAssertFalse(folderOnFile.existingIsDirectory)
    XCTAssertTrue(folderOnFile.incomingIsDirectory)
  }

  func testSelfClashSkipsMoveAndKeepsBothForCopy() throws {
    let file = try sandbox.file("a.txt", bytes: 1)
    let movePlan = scanner.scan(kind: .move, sources: [file], destination: sandbox.root)
    XCTAssertTrue(movePlan.isEmpty)
    let copyPlan = scanner.scan(kind: .copy, sources: [file], destination: sandbox.root)
    XCTAssertEqual(copyPlan.steps.first?.autoKeepBoth, true)
    XCTAssertTrue(copyPlan.conflicts.isEmpty)
  }

  func testMissingSourceIsRejectedAndMoveCountsAtomic() throws {
    let dest = try sandbox.dir("dest")
    let folder = try sandbox.dir("folder")
    try sandbox.file("x", in: folder)
    try sandbox.file("y", in: folder)
    let missing = sandbox.root.appendingPathComponent("missing")
    let plan = scanner.scan(kind: .move, sources: [folder, missing], destination: dest)
    XCTAssertEqual(plan.rejected.map(\.source), [missing])
    XCTAssertEqual(plan.totalItems, 1, "same-volume move of a folder is one atomic step")
    XCTAssertTrue(FSIdentity.sameVolume(folder, dest))
  }

  func testASourceReachedThroughALinkedFolderIsASelfClashNotAReplace() throws {
    let real = try sandbox.dir("real")
    let file = try sandbox.file("f.txt", bytes: 3, in: real)
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    let throughLink = link.appendingPathComponent("f.txt")
    XCTAssertTrue(
      scanner.scan(kind: .move, sources: [throughLink], destination: real).isEmpty,
      "moving a file onto itself is nothing")
    let copy = scanner.scan(kind: .copy, sources: [throughLink], destination: real)
    XCTAssertTrue(copy.conflicts.isEmpty, "never a Replace: that would trash the source itself")
    XCTAssertEqual(copy.steps.map(\.autoKeepBoth), [true], "a copy becomes 'f 2.txt'")
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  func testTwoSourcesWithOneNameTakeTheNameAndName2() throws {
    let a = try sandbox.dir("a")
    let b = try sandbox.dir("b")
    let dest = try sandbox.dir("dest")
    let first = try sandbox.file("x.txt", bytes: 1, in: a)
    let second = try sandbox.file("x.txt", bytes: 2, in: b)
    let plan = scanner.scan(kind: .move, sources: [first, second], destination: dest)
    XCTAssertEqual(
      plan.steps.map(\.autoKeepBoth), [false, true], "the second lands as 'x 2.txt'")
    XCTAssertTrue(plan.conflicts.isEmpty)

    try sandbox.file("x.txt", bytes: 9, in: dest)
    let clashing = scanner.scan(kind: .copy, sources: [first, second], destination: dest)
    XCTAssertEqual(
      clashing.conflicts.map(\.source), [first.standardizedFileURL],
      "only the first is a question for the user")
    XCTAssertEqual(
      clashing.steps.map(\.autoKeepBoth), [true], "the second never competes for the same answer")

    // e + combining acute
    let decomposed = try sandbox.file("caf\u{0065}\u{0301}.txt", bytes: 1, in: a)
    let composed = try sandbox.file("caf\u{00E9}.txt", bytes: 1, in: b)
    let unicode = scanner.scan(kind: .copy, sources: [decomposed, composed], destination: dest)
    XCTAssertEqual(
      unicode.steps.map(\.autoKeepBoth), [false, true],
      "one name to the volume, whatever the normalization")
    if try sandbox.isCaseInsensitive() {
      let upper = try sandbox.file("Y.txt", bytes: 1, in: a)
      let lower = try sandbox.file("y.txt", bytes: 1, in: b)
      XCTAssertEqual(
        scanner.scan(kind: .copy, sources: [upper, lower], destination: dest).steps.map(
          \.autoKeepBoth), [false, true])
      // Folded the full Unicode way, as the volume does, not just lowercased.
      let sharp = try sandbox.file("Straße.txt", bytes: 1, in: a)
      let doubled = try sandbox.file("Strasse.txt", bytes: 1, in: b)
      XCTAssertEqual(
        scanner.scan(kind: .copy, sources: [sharp, doubled], destination: dest).steps.map(
          \.autoKeepBoth), [false, true])
    }
  }

  /// The plan names the destination as the caller did: Keep Both builds its
  /// target in the same spelling as the conflict's destination.
  func testThePlanKeepsTheCallersDestinationSpelling() throws {
    let dest = try sandbox.dir("dest")
    guard dest.path.hasPrefix("/var/") else { throw XCTSkip("the sandbox is not under /var") }
    let file = try sandbox.file("a.txt")
    let spelled = URL(fileURLWithPath: "/private" + dest.path, isDirectory: true)
    let plan = ConflictScanner().scan(kind: .copy, sources: [file], destination: spelled)
    XCTAssertEqual(plan.destination.path, spelled.path)
  }

  /// A folder moved out of a folder of the same name: the conflict knows the
  /// item in the way holds the one arriving.
  func testTheScannerMarksTheParentThatHoldsTheArrivingFolder() throws {
    let a = try sandbox.dir("A")
    let inner = try sandbox.dir("B", in: try sandbox.dir("B", in: a))
    let sibling = try sandbox.dir("C", in: try sandbox.dir("elsewhere"))
    _ = try sandbox.dir("C", in: a)
    let plan = ConflictScanner().scan(kind: .move, sources: [inner, sibling], destination: a)
    let marked = Dictionary(
      uniqueKeysWithValues: plan.conflicts.map { ($0.name, $0.existingHoldsSource) })
    XCTAssertEqual(marked, ["B": true, "C": false])
  }

  /// A link to a folder opens as that folder: transferring the folder into
  /// the link is transferring it into itself, a copy that would never end.
  func testAFolderIsNotTransferredIntoItselfThroughALink() throws {
    let folder = try sandbox.dir("B", in: try sandbox.dir("A"))
    try sandbox.file("x.txt", bytes: 1, in: folder)
    let manager = FileManager.default
    let link = sandbox.root.appendingPathComponent("link")
    try manager.createSymbolicLink(at: link, withDestinationURL: folder)
    let linkToLink = sandbox.root.appendingPathComponent("link to link")
    try manager.createSymbolicLink(at: linkToLink, withDestinationURL: link)
    let deepLink = try sandbox.dir("one/two/three").appendingPathComponent("link")
    try manager.createSymbolicLink(at: deepLink, withDestinationURL: folder)

    for destination in [link, linkToLink, deepLink] {
      for kind in [OperationKind.move, .copy] {
        let plan = ConflictScanner().scan(kind: kind, sources: [folder], destination: destination)
        XCTAssertEqual(plan.steps, [], "\(kind) into \(destination.lastPathComponent)")
        XCTAssertEqual(plan.conflicts.count, 0, "\(kind) into \(destination.lastPathComponent)")
        XCTAssertEqual(plan.rejected.map(\.source.lastPathComponent), ["B"], "\(kind)")
      }
    }
  }
}
