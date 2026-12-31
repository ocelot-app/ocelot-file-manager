import XCTest

final class ArchiveEditStoreTests: XCTestCase {
  private var sandbox: Sandbox!
  private var store: ArchiveEditStore!
  private var archive: URL!

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    store = ArchiveEditStore(root: sandbox.root.appendingPathComponent("ArchiveFiles"))
    archive = sandbox.root.appendingPathComponent("docs.zip")
  }

  override func tearDown() { sandbox.tearDown() }

  private func entry(_ path: String, size: Int64 = 5, modified: TimeInterval = 1_700_000_000)
    -> ArchiveEntry
  {
    ArchiveEntry(
      path: path, isDirectory: false, size: size,
      modified: Date(timeIntervalSince1970: modified), locator: .tar(dataOffset: 0))
  }

  /// A file as the materializer leaves it: the entry's bytes with the entry's date.
  private func extracted(_ text: String, for entry: ArchiveEntry) throws -> URL {
    let file = sandbox.root.appendingPathComponent("extracted-\(UUID().uuidString)")
    try Data(text.utf8).write(to: file)
    ArchiveMaterializer.stamp(file, for: entry)
    return file
  }

  private func open(_ path: String, holding text: String = "12345") throws
    -> ArchiveEditStore.Adoption
  {
    let entry = entry(path, size: Int64(text.utf8.count))
    return try store.adopt(try extracted(text, for: entry), archive: archive, entry: entry)
  }

  /// What an app does when it saves: other bytes, a later date.
  private func save(_ text: String, into file: URL, atomically: Bool = false) throws {
    try Data(text.utf8).write(to: file, options: atomically ? .atomic : [])
  }

  private func state(_ adoption: ArchiveEditStore.Adoption) throws -> ArchiveEditStore.CopyState {
    store.state(of: try XCTUnwrap(store.record(forKey: adoption.record.key)))
  }

  // MARK: Where the copy lives

  func testTheCopyIsOutsideTheTemporaryFolder() throws {
    let root = ArchiveEditStore.defaultRoot.path
    XCTAssertFalse(root.hasPrefix(NSTemporaryDirectory()))
    XCTAssertFalse(root.hasPrefix(TemporaryFolders.root.path))
    XCTAssertTrue(root.hasPrefix(PersistenceService.dataFolderURL.path))
    // The folder's name does not follow the archive's date or size.
    let first = try open("sub/report.txt")
    try Data("the archive grew".utf8).write(to: archive)
    XCTAssertEqual(try open("sub/report.txt").file, first.file)
    XCTAssertEqual(first.file.lastPathComponent, "report.txt")
  }

  func testNamesThatDifferByCaseAreTwoCopies() throws {
    let lower = try open("readme.txt", holding: "lower")
    let upper = try open("README.txt", holding: "UPPER")
    let composed = try open("caf\u{E9}.txt", holding: "one letter")
    let decomposed = try open("cafe\u{301}.txt", holding: "two letters")
    XCTAssertNotEqual(
      lower.file.deletingLastPathComponent(), upper.file.deletingLastPathComponent())
    XCTAssertNotEqual(
      composed.file.deletingLastPathComponent(), decomposed.file.deletingLastPathComponent())
    XCTAssertEqual(try Data(contentsOf: lower.file), Data("lower".utf8))
    XCTAssertEqual(try Data(contentsOf: upper.file), Data("UPPER".utf8))
    XCTAssertEqual(store.records().count, 4)
  }

  func testANameCannotLeadOutOfItsFolder() {
    XCTAssertEqual(ArchiveEditStore.fileName(for: "a/b/c.txt"), "c.txt")
    XCTAssertEqual(ArchiveEditStore.fileName(for: "a/.."), "file")
    XCTAssertEqual(ArchiveEditStore.fileName(for: "."), "file")
    XCTAssertEqual(ArchiveEditStore.fileName(for: ""), "file")
    XCTAssertEqual(ArchiveEditStore.fileName(for: "a/b\0c"), "file")
  }

  // MARK: State

  func testAnAtomicSaveIsSeen() throws {
    let opened = try open("a.txt")
    XCTAssertEqual(try state(opened), .unchanged)
    // Another file takes the copy's place, as most apps save.
    try save("54321", into: opened.file, atomically: true)
    guard case .changed(let stamp?) = try state(opened) else { return XCTFail("not seen") }
    XCTAssertEqual(stamp.size, 5)
    // Written in place, with another size.
    let other = try open("b.txt")
    try save("longer text", into: other.file)
    XCTAssertEqual(try state(other), .changed(RemoteEditStore.stamp(of: other.file)))
  }

  func testADeletedCopyAsksNothing() throws {
    let opened = try open("a.txt")
    try FileManager.default.removeItem(at: opened.file)
    XCTAssertEqual(try state(opened), .missing)
    // A folder or a link in its place is no file to put into an archive.
    try FileManager.default.createDirectory(at: opened.file, withIntermediateDirectories: false)
    XCTAssertEqual(try state(opened), .changed(nil))
  }

  // MARK: Opening again

  func testOpeningAgainReusesTheCopy() throws {
    let first = try open("a.txt")
    let second = try open("a.txt")
    XCTAssertEqual(second.file, first.file)
    XCTAssertFalse(second.holdsChanges)
    XCTAssertEqual(try state(second), .unchanged)
    // With changes nobody answered about, the changed copy is what opens.
    try save("my edits", into: first.file)
    let third = try open("a.txt")
    XCTAssertTrue(third.holdsChanges)
    XCTAssertEqual(try Data(contentsOf: third.file), Data("my edits".utf8))
    XCTAssertEqual(third.record, second.record)
  }

  /// Gives up the save the copy holds now.
  private func decline(_ opened: ArchiveEditStore.Adoption) throws {
    let record = try XCTUnwrap(store.record(forKey: opened.record.key))
    try store.decline(record, at: try XCTUnwrap(RemoteEditStore.stamp(of: opened.file)))
  }

  func testOpeningAgainAfterDontUpdateStartsOver() throws {
    let first = try open("a.txt")
    try save("edits to give up", into: first.file)
    try decline(first)
    XCTAssertNotNil(store.record(forKey: first.record.key)?.declinedSave)
    let second = try open("a.txt")
    XCTAssertFalse(second.holdsChanges)
    XCTAssertNil(second.record.declinedSave)
    XCTAssertEqual(try Data(contentsOf: second.file), Data("12345".utf8))
    XCTAssertEqual(try state(second), .unchanged)
  }

  /// "Don't Update" gives up one save. What the app saves afterwards is new
  /// work: neither an Open nor the cleanup removes it.
  func testSavesAfterDontUpdateAreKept() throws {
    let first = try open("a.txt")
    try save("edits to give up", into: first.file)
    try decline(first)
    try save("an hour of later work", into: first.file)
    store.sweep(now: Date() + 90 * day)
    let second = try open("a.txt")
    XCTAssertTrue(second.holdsChanges)
    XCTAssertEqual(try Data(contentsOf: second.file), Data("an hour of later work".utf8))
  }

  /// A record of an earlier version says only that there was an answer, not
  /// about which save: the copy is kept and asked about once more.
  func testAnAnswerOfAnEarlierVersionGivesNothingUp() throws {
    let opened = try open("a.txt")
    try save("perhaps later work", into: opened.file)
    let file = store.root.appendingPathComponent(opened.record.key).appendingPathExtension("json")
    var json = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    json["declined"] = true
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    store.sweep(now: Date() + 90 * day)
    XCTAssertTrue(try open("a.txt").holdsChanges)
  }

  /// Changes saved to a file of their own are settled, but the copy is
  /// then not the entry: the next Open takes a fresh one.
  func testACopySavedElsewhereGivesWay() throws {
    let first = try open("a.txt")
    try save("saved beside the archive", into: first.file)
    let snapshot = try store.snapshot(of: first.record)
    try store.settle(first.record, at: snapshot.stamp, entry: nil)
    XCTAssertEqual(try state(first), .unchanged)
    let second = try open("a.txt")
    XCTAssertEqual(try Data(contentsOf: second.file), Data("12345".utf8))
    XCTAssertFalse(second.record.differsFromEntry)
  }

  func testAnOlderEntrysCopyGivesWay() throws {
    let first = try open("a.txt", holding: "old entry")
    // The archive was written again: the entry is another one now.
    let second = try open("a.txt", holding: "the new entry")
    XCTAssertEqual(second.file, first.file)
    XCTAssertEqual(try Data(contentsOf: second.file), Data("the new entry".utf8))
    XCTAssertNotEqual(second.record.entry, first.record.entry)
  }

  func testAnUnknownFileAtTheCopysPlaceIsKept() throws {
    let first = try open("a.txt")
    let folder = first.file.deletingLastPathComponent()
    let record = folder.appendingPathExtension("json")
    // The record is lost; the file holds what the archive holds: replaced quietly.
    try FileManager.default.removeItem(at: record)
    _ = try open("a.txt")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["a.txt"])
    // The record is lost and the file is somebody's work: it stays, under a free name.
    try FileManager.default.removeItem(at: record)
    try save("somebody's work", into: first.file)
    let again = try open("a.txt")
    XCTAssertEqual(try Data(contentsOf: again.file), Data("12345".utf8))
    XCTAssertEqual(
      try Data(contentsOf: folder.appendingPathComponent("a 2.txt")), Data("somebody's work".utf8))
  }

  func testTheCopyKeepsTheExecuteBit() throws {
    let entry = entry("run.sh")
    let file = try extracted("12345", for: entry)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    let opened = try store.adopt(file, archive: archive, entry: entry)
    let mode = try FileManager.default.attributesOfItem(atPath: opened.file.path)[.posixPermissions]
    XCTAssertEqual(mode as? Int, 0o755)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  // MARK: Records are foreign data

  func testARecordThatIsNotOursIsNotRead() throws {
    let opened = try open("a.txt")
    let record = opened.file.deletingLastPathComponent().appendingPathExtension("json")
    // Under another name it would point this copy's update at another archive.
    let moved = store.root.appendingPathComponent(String(repeating: "0", count: 32) + ".json")
    try FileManager.default.copyItem(at: record, to: moved)
    XCTAssertEqual(store.records().count, 1)
    try Data(count: ArchiveEditStore.maxRecordBytes + 1).write(to: record)
    XCTAssertEqual(store.records().count, 0)
    try Data("{}".utf8).write(to: record)
    XCTAssertNil(store.record(forKey: opened.record.key))
  }

  // MARK: Snapshots

  func testSnapshotOfACopyStillWritten() throws {
    let opened = try open("a.txt")
    try save("first save", into: opened.file)
    let snapshot = try store.snapshot(of: opened.record)
    XCTAssertEqual(snapshot.file.lastPathComponent, "a.txt")
    XCTAssertEqual(snapshot.stamp, RemoteEditStore.stamp(of: opened.file))
    // The app saves again while the archive is written: the snapshot is the first save.
    try save("second save, longer", into: opened.file)
    XCTAssertEqual(try Data(contentsOf: snapshot.file), Data("first save".utf8))
    // That save is settled; the second one is still a change.
    try store.settle(opened.record, at: snapshot.stamp, entry: nil)
    guard case .changed = try state(opened) else { return XCTFail("the second save is lost") }
    store.removeSnapshot(of: opened.record)
    XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.file.path))
    // No file to copy.
    try FileManager.default.removeItem(at: opened.file)
    XCTAssertThrowsError(try store.snapshot(of: opened.record)) { error in
      XCTAssertEqual(error as? ArchiveEditStore.Failure, .notAFile("a.txt"))
    }
  }

  /// The user locks the file they edit; a copy of it is locked as well.
  func testALockedCopyIsReadAgainAndAgain() throws {
    let opened = try open("a.txt")
    defer { lchflags(opened.file.path, 0) }
    for text in ["first", "the second save"] {
      lchflags(opened.file.path, 0)
      try save(text, into: opened.file)
      XCTAssertEqual(lchflags(opened.file.path, UInt32(UF_IMMUTABLE)), 0)
      let snapshot = try store.snapshot(of: opened.record)
      XCTAssertEqual(try Data(contentsOf: snapshot.file), Data(text.utf8))
    }
    // One is still there when the app ends: the next launch removes it.
    store.sweep()
    let names = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
    XCTAssertEqual(names.filter { $0.hasSuffix(".update") }, [])
    XCTAssertEqual(try Data(contentsOf: opened.file), Data("the second save".utf8))
  }

  /// An answer to a question about an earlier copy says nothing of this one.
  func testAnOldAnswerLeavesANewRecordAlone() throws {
    let old = try open("a.txt").record
    let entry = entry("a.txt", size: 9)
    let new = try store.adopt(
      try extracted("new entry", for: entry), archive: archive, entry: entry, now: Date() + 60)
    XCTAssertNotEqual(old, new.record)
    try store.decline(old, at: old.baseline)
    try store.settle(old, at: old.baseline, entry: nil)
    XCTAssertEqual(store.record(forKey: old.key), new.record)
  }

  // MARK: The launch cleanup

  /// Written by another version, perhaps: its file may be someone's work.
  func testSweepKeepsARecordItCannotReadWhileItsFileIsThere() throws {
    let opened = try open("a.txt")
    let record = store.root.appendingPathComponent(opened.record.key).appendingPathExtension("json")
    try Data(#"{"from": "another version"}"#.utf8).write(to: record)
    store.sweep(now: Date() + 90 * day)
    XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: opened.file.path))
    try FileManager.default.removeItem(at: opened.file)
    store.sweep()
    XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
  }

  private let day: TimeInterval = 24 * 60 * 60

  func testSweepKeepsAChangedCopyHoweverOld() throws {
    let opened = try open("a.txt")
    try save("work nobody answered about", into: opened.file)
    store.sweep(now: Date().addingTimeInterval(400 * day))
    XCTAssertEqual(try Data(contentsOf: opened.file), Data("work nobody answered about".utf8))
    XCTAssertNotNil(store.record(forKey: opened.record.key))
  }

  func testSweepRemovesAnUnchangedCopyAfterADay() throws {
    let opened = try open("a.txt")
    store.sweep(now: Date().addingTimeInterval(day / 2))
    XCTAssertTrue(FileManager.default.fileExists(atPath: opened.file.path))
    store.sweep(now: Date().addingTimeInterval(2 * day))
    XCTAssertFalse(FileManager.default.fileExists(atPath: opened.file.path))
    // The app may still hold the file: its folder and record wait for a late save.
    XCTAssertNotNil(store.record(forKey: opened.record.key))
    try save("a late save", into: opened.file)
    guard case .changed = try state(opened) else { return XCTFail("the late save is not seen") }
    store.sweep(now: Date().addingTimeInterval(60 * day))
    XCTAssertEqual(try Data(contentsOf: opened.file), Data("a late save".utf8))
  }

  func testSweepForgetsAnUnusedCopyAfterAMonth() throws {
    let opened = try open("a.txt")
    store.sweep(now: Date().addingTimeInterval(31 * day))
    XCTAssertNil(store.record(forKey: opened.record.key))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path), [])
  }

  func testSweepRemovesADeclinedCopy() throws {
    let opened = try open("a.txt")
    try save("edits given up", into: opened.file)
    try decline(opened)
    store.sweep(now: Date().addingTimeInterval(day / 2))
    XCTAssertTrue(FileManager.default.fileExists(atPath: opened.file.path))
    store.sweep(now: Date().addingTimeInterval(2 * day))
    XCTAssertFalse(FileManager.default.fileExists(atPath: opened.file.path))
    // The app may still hold the file: a late save is new work, and stays.
    try save("a late save", into: opened.file)
    store.sweep(now: Date().addingTimeInterval(60 * day))
    XCTAssertEqual(try Data(contentsOf: opened.file), Data("a late save".utf8))
  }

  func testSweepKeepsAFolderWithOtherFiles() throws {
    let opened = try open("a.txt")
    let folder = opened.file.deletingLastPathComponent()
    let export = folder.appendingPathComponent("a.pdf")
    try Data("an export saved beside the copy".utf8).write(to: export)
    try Data().write(to: folder.appendingPathComponent(".DS_Store"))
    store.sweep(now: Date().addingTimeInterval(31 * day))
    XCTAssertFalse(FileManager.default.fileExists(atPath: opened.file.path))
    XCTAssertEqual(try Data(contentsOf: export), Data("an export saved beside the copy".utf8))
    // A folder no record names is never touched either.
    store.sweep(now: Date().addingTimeInterval(400 * day))
    XCTAssertTrue(FileManager.default.fileExists(atPath: export.path))
  }

  func testSweepRemovesWhatAnEndedUpdateLeft() throws {
    let opened = try open("a.txt")
    try save("saved", into: opened.file)
    let snapshot = try store.snapshot(of: opened.record)
    store.sweep()
    XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.file.path))
    XCTAssertEqual(try Data(contentsOf: opened.file), Data("saved".utf8))
  }
}
