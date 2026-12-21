import XCTest

/// Hidden staging items are noted while they exist; what a crash left behind
/// is removed at the next launch, and nothing else ever is.
final class StagingLedgerTests: XCTestCase {
  var sandbox: Sandbox!
  var notes: URL { sandbox.root.appendingPathComponent("notes", isDirectory: true) }

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    StagingLedger.folder = notes
  }

  override func tearDown() {
    StagingLedger.folder = nil
    sandbox.tearDown()
  }

  private func noteFiles() -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: notes, includingPropertiesForKeys: nil))
      ?? []
  }

  /// A note as a run that died would have left it: a process number no one holds.
  private func leaveNote(about item: URL, pid: Int32 = 99_999) throws {
    try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
    let entry = StagingLedger.Entry(path: item.path, pid: pid)
    try JSONEncoder().encode(entry).write(
      to: notes.appendingPathComponent(UUID().uuidString + ".json"))
  }

  private func stagingItem(in dir: URL? = nil) throws -> URL {
    try sandbox.file(StagingLedger.stagingName(), bytes: 4, in: dir)
  }

  func testOnlyOcelotsOwnHiddenNamesCountAsStaging() {
    XCTAssertTrue(StagingLedger.isStagingName(StagingLedger.stagingName()))
    XCTAssertFalse(StagingLedger.isStagingName(".ocelot-notes.partial"))
    XCTAssertFalse(StagingLedger.isStagingName("Report.partial"))
    XCTAssertFalse(StagingLedger.isStagingName(".ocelot-\(UUID().uuidString).partial.zip"))
  }

  func testABigFileIsStagedNotedAndCrossedOutOnceInPlace() throws {
    let size = Int(FileCopier.stagedCopyMinimumBytes) * 3
    let source = try sandbox.file("big.bin", bytes: size)
    let dest = try sandbox.dir("dest")
    let target = dest.appendingPathComponent("big.bin")
    let seen = Seen()
    let copier = FileCopier(clones: false, reportInterval: .zero)
    try copier.copy(source, to: target, size: Int64(size)) { _ in
      let names = (try? FileManager.default.contentsOfDirectory(atPath: dest.path)) ?? []
      seen.add(names.contains(where: StagingLedger.isStagingName) && !names.contains("big.bin"))
    }
    XCTAssertTrue(seen.any, "written under a hidden name, the real one appears only when whole")
    XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: source))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), ["big.bin"])
    XCTAssertEqual(noteFiles(), [], "the note is crossed out")
  }

  func testABigFileIsRefusedBeforeItsBytesWhenTheNameIsTaken() throws {
    let size = Int(FileCopier.stagedCopyMinimumBytes) * 2
    let source = try sandbox.file("big.bin", bytes: size)
    let taken = try sandbox.file("taken.bin", bytes: 3)
    let reports = Seen()
    XCTAssertThrowsError(
      try FileCopier().copy(source, to: taken, size: Int64(size)) { _ in reports.add(true) }
    ) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
    }
    XCTAssertFalse(reports.any)
    XCTAssertEqual(try Data(contentsOf: taken).count, 3)
  }

  /// A locked file's copy is locked too, and could be neither renamed into
  /// place nor removed: it goes straight to its name, leaving nothing hidden.
  func testALockedBigFileIsCopiedStraightToItsName() throws {
    let size = Int(FileCopier.stagedCopyMinimumBytes) * 2
    let source = try sandbox.file("locked.bin", bytes: size)
    let dest = try sandbox.dir("dest")
    let target = dest.appendingPathComponent("locked.bin")
    let fm = FileManager.default
    try fm.setAttributes([.immutable: true], ofItemAtPath: source.path)
    defer {
      for url in [source, target] {
        try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
      }
    }
    try FileCopier(clones: false, reportInterval: .zero).copy(
      source, to: target, size: Int64(size)
    ) { _ in }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["locked.bin"])
    XCTAssertEqual(noteFiles(), [])
  }

  /// A drop box takes new files but cannot be read: a staging item there
  /// could be neither checked nor removed, so the copy goes to its name.
  func testABigFileGoesStraightToItsNameInADropBox() throws {
    let size = Int(FileCopier.stagedCopyMinimumBytes) * 2
    let source = try sandbox.file("big.bin", bytes: size)
    let dropBox = try sandbox.dir("Drop Box")
    let target = dropBox.appendingPathComponent("big.bin")
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: dropBox.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dropBox.path) }
    XCTAssertTrue(FileCopier.isWriteOnly(dropBox))
    let seen = Seen()
    try FileCopier(clones: false, reportInterval: .zero).copy(
      source, to: target, size: Int64(size)
    ) { _ in seen.add(FileManager.default.fileExists(atPath: target.path)) }
    XCTAssertTrue(seen.any, "written under its own name from the start")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dropBox.path)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: dropBox.path), ["big.bin"])
    XCTAssertEqual(noteFiles(), [])
  }

  func testOnlyAFolderThatCannotBeReadButTakesFilesIsADropBox() throws {
    let folder = try sandbox.dir("folder")
    let fm = FileManager.default
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    XCTAssertFalse(FileCopier.isWriteOnly(folder))
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    XCTAssertFalse(FileCopier.isWriteOnly(folder), "read-only: the copy fails on its own")
  }

  func testASweepRemovesWhatADeadRunLeftAndForgetsIt() async throws {
    let leftover = try stagingItem()
    try leaveNote(about: leftover)
    await StagingLedger.sweep()
    XCTAssertFalse(FSIdentity.exists(leftover))
    XCTAssertEqual(noteFiles(), [])
  }

  func testASweepLeavesTheStagingOfARunningProcessAlone() async throws {
    let inFlight = try stagingItem()
    try leaveNote(about: inFlight, pid: getpid())
    await StagingLedger.sweep()
    XCTAssertTrue(FSIdentity.exists(inFlight), "this process is still copying it")
    XCTAssertEqual(noteFiles().count, 1)
  }

  /// A note is only a hint: whatever it names that is not a staging item stays.
  func testASweepNeverRemovesAnItemWithoutAStagingName() async throws {
    let folder = try sandbox.dir("Projects")
    try sandbox.file("plan.txt", in: folder)
    try leaveNote(about: folder)
    await StagingLedger.sweep()
    XCTAssertTrue(FSIdentity.exists(folder.appendingPathComponent("plan.txt")))
    XCTAssertEqual(noteFiles(), [], "the note is dropped as not ours")
  }

  /// The folder is gone (an unplugged disk): the note waits for it, then is forgotten.
  func testANoteWaitsForItsFolderToComeBack() async throws {
    let absent = sandbox.root.appendingPathComponent("Volume/\(StagingLedger.stagingName())")
    try leaveNote(about: absent)
    await StagingLedger.sweep()
    XCTAssertEqual(noteFiles().count, 1, "kept while the folder is away")
    let later = Date().addingTimeInterval(StagingLedger.keptWhileAbsent + 60)
    await StagingLedger.sweep(now: later)
    XCTAssertEqual(noteFiles(), [], "forgotten after that")
  }

  func testATornNoteIsDropped() async throws {
    try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
    try Data("{\"pa".utf8).write(to: notes.appendingPathComponent("torn.json"))
    await StagingLedger.sweep()
    XCTAssertEqual(noteFiles(), [])
  }
}

private final class Seen: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`: written from the copying thread, read by the test.
  private var stored = false

  func add(_ value: Bool) {
    lock.lock()
    defer { lock.unlock() }
    stored = stored || value
  }

  var any: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
