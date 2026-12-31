import XCTest

/// The copies of server files opened in other apps: a changed copy is never
/// replaced or deleted, whatever else is cleaned up.
final class RemoteEditStoreTests: XCTestCase {
  private var sandbox: Sandbox!
  private var store: RemoteEditStore!
  private let remote =
    URL(string: "davs://cloud.example.com/docs/report.txt")
    ?? URL(
      fileURLWithPath: "/")
  private let version = RemoteVersion(etag: "\"v1\"", size: 5, modified: nil)
  private let longAgo = Date(timeIntervalSinceNow: -30 * 24 * 60 * 60)
  /// Past the day an unused copy is kept. A copy's last use is its file's
  /// own date too, which a test cannot set back, so the sweeps look ahead.
  private let twoDaysOn = Date(timeIntervalSinceNow: 2 * 24 * 60 * 60)

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    store = RemoteEditStore(root: sandbox.root.appendingPathComponent("ServerFiles"))
  }

  override func tearDown() { sandbox.tearDown() }

  private func download(_ text: String) throws -> URL {
    let url = sandbox.root.appendingPathComponent("download-\(UUID().uuidString)")
    try Data(text.utf8).write(to: url)
    return url
  }

  /// Saves `text` the way most apps do: a new file moved over the old one.
  private func save(_ text: String, to url: URL) throws {
    let fresh = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try Data(text.utf8).write(to: fresh)
    _ = try FileManager.default.replaceItemAt(url, withItemAt: fresh)
  }

  private func text(at url: URL) -> String? {
    (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
  }

  private var trashed: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: sandbox.trash.path)) ?? []
  }

  // MARK: State

  func testACopyIsUnchangedUntilAnAppSavesIt() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    let file = store.fileURL(for: remote)
    XCTAssertEqual(file.lastPathComponent, "report.txt", "apps show the name the user knows")
    XCTAssertEqual(store.state(of: record), .unchanged)
    XCTAssertEqual(store.record(for: remote), record)

    try save("hello, world", to: file)
    guard case .changed(let stamp?) = store.state(of: record) else {
      return XCTFail("a saved copy must read as changed")
    }
    XCTAssertEqual(stamp.size, 12)

    try FileManager.default.removeItem(at: file)
    XCTAssertEqual(store.state(of: record), .missing)
  }

  func testAWriteInPlaceOfTheSameSizeIsAChange() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    let file = store.fileURL(for: remote)
    // Same bytes count, written into the same file a moment later.
    let later = Darwin.timespec(tv_sec: record.baseline.seconds + 2, tv_nsec: 0)
    var times = [later, later]
    try Data("HELLO".utf8).write(to: file)
    XCTAssertEqual(utimensat(AT_FDCWD, file.path, &times, 0), 0)
    guard case .changed = store.state(of: record) else {
      return XCTFail("the date alone must give the save away")
    }
  }

  func testALinkOrFolderInPlaceOfTheCopyIsNeverReadAsTheFile() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    let file = store.fileURL(for: remote)
    let secret = try sandbox.file("secret.txt", bytes: 5)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: secret)
    XCTAssertEqual(store.state(of: record), .changed(nil))
    XCTAssertThrowsError(try store.snapshot(of: record)) { error in
      XCTAssertEqual(error as? RemoteEditStore.Failure, .notAFile("report.txt"))
    }
  }

  // MARK: Downloads

  func testAFreshDownloadNeverReplacesAChangedCopy() throws {
    _ = try store.adopt(try download("hello"), of: remote, version: version)
    try save("my edit", to: store.fileURL(for: remote))
    let fresh = try download("server's new text")
    XCTAssertThrowsError(try store.adopt(fresh, of: remote, version: version)) { error in
      XCTAssertEqual(error as? RemoteEditStore.Failure, .hasChanges("report.txt"))
    }
    XCTAssertEqual(text(at: store.fileURL(for: remote)), "my edit")
  }

  func testANewerVersionGetsACopyOfItsOwn() throws {
    let old = try store.adopt(try download("hello"), of: remote, version: version)
    let newer = RemoteVersion(etag: "\"v2\"", size: 3, modified: nil)
    let record = try store.adopt(try download("new"), of: remote, version: newer)
    XCTAssertEqual(text(at: store.fileURL(for: remote)), "new")
    XCTAssertEqual(record.server, newer)
    XCTAssertEqual(store.state(of: record), .unchanged)
    XCTAssertEqual(text(at: store.fileURL(for: old)), "hello")
    XCTAssertEqual(store.record(forKey: old.key), old, "its origin stays the version it is")
    XCTAssertEqual(store.records(of: remote), [record, old])

    // The same version once more takes the place of its unchanged copy.
    let same = try store.adopt(try download("new"), of: remote, version: newer)
    XCTAssertEqual(same.key, record.key)

    // Both go when nobody uses them.
    store.sweep(now: Date().addingTimeInterval(2 * 24 * 60 * 60))
    XCTAssertFalse(sandbox.exists(store.fileURL(for: old)))
    XCTAssertFalse(sandbox.exists(store.fileURL(for: record)))
    XCTAssertEqual(store.records(of: remote).count, 2, "a late save is still known")
  }

  /// Without its record nobody can say whether the file holds changes.
  func testACopyWithoutARecordGoesToTheTrashNotAway() throws {
    let folder = store.folder(for: remote)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("maybe an edit".utf8).write(to: store.fileURL(for: remote))
    _ = try store.adopt(try download("hello"), of: remote, version: version)
    XCTAssertEqual(text(at: store.fileURL(for: remote)), "hello")
    XCTAssertEqual(trashed, ["report.txt"])
  }

  func testANameThatWouldLeaveTheCopysFolderIsNotUsed() throws {
    for address in ["davs://h/docs/%2E%2E", "davs://h/docs/.", "davs://h/", "davs://h"] {
      let odd = try XCTUnwrap(URL(string: address))
      let file = store.fileURL(for: odd)
      XCTAssertEqual(file.lastPathComponent, "download", address)
      XCTAssertEqual(file.deletingLastPathComponent(), store.folder(for: odd), address)
    }
  }

  // MARK: Records

  func testARecordThatNamesAnotherAddressIsNotRead() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    let other = try XCTUnwrap(URL(string: "davs://cloud.example.com/docs/other.txt"))
    let foreign = RemoteEditStore.Record(
      remote: other, server: version, baseline: record.baseline, opened: Date())
    // Written under the first file's key: its copy would be uploaded to `other`.
    let recordFile = store.root.appendingPathComponent(RemoteEditStore.key(for: remote))
      .appendingPathExtension("json")
    try JSONEncoder().encode(foreign).write(to: recordFile)
    XCTAssertNil(store.record(for: remote))
    XCTAssertEqual(store.records(), [])
  }

  func testAnOversizedOrBrokenRecordIsNotRead() throws {
    _ = try store.adopt(try download("hello"), of: remote, version: version)
    let recordFile = store.root.appendingPathComponent(RemoteEditStore.key(for: remote))
      .appendingPathExtension("json")
    try Data(repeating: 0x20, count: RemoteEditStore.maxRecordBytes + 1).write(to: recordFile)
    XCTAssertNil(store.record(for: remote))
    try Data("{".utf8).write(to: recordFile)
    XCTAssertNil(store.record(for: remote))
  }

  // MARK: Uploads

  func testASnapshotIsTheSaveThatWasCopied() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    try save("my edit", to: store.fileURL(for: remote))
    let snapshot = try store.snapshot(of: record)
    XCTAssertEqual(snapshot.file.lastPathComponent, "report.txt", "an upload keeps the name")
    XCTAssertEqual(text(at: snapshot.file), "my edit")
    XCTAssertEqual(snapshot.stamp, RemoteEditStore.stamp(of: store.fileURL(for: remote)))
    store.removeSnapshot(of: record)
    XCTAssertFalse(sandbox.exists(snapshot.file))
    XCTAssertEqual(text(at: store.fileURL(for: remote)), "my edit")
  }

  // MARK: Letting go

  /// The app that holds the copy saves between the look and the removal.
  func testRemovingAnUnchangedCopySparesASaveMadeMeanwhile() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    let copy = store.fileURL(for: remote)
    try save("saved a moment ago", to: copy)
    XCTAssertFalse(RemoteEditStore.removeUnchanged(copy, since: record.baseline))
    XCTAssertEqual(text(at: copy), "saved a moment ago")
    let folder = copy.deletingLastPathComponent().path
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder), [copy.lastPathComponent])
    let saved = try XCTUnwrap(RemoteEditStore.stamp(of: copy))
    XCTAssertTrue(RemoteEditStore.removeUnchanged(copy, since: saved))
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
  }

  func testDiscardMovesTheChangedCopyToTheTrash() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    try save("my edit", to: store.fileURL(for: remote))
    try store.discard(record)
    XCTAssertNil(store.record(for: remote))
    XCTAssertFalse(sandbox.exists(store.folder(for: remote)))
    let kept = sandbox.trash.appendingPathComponent(RemoteEditStore.key(for: remote))
      .appendingPathComponent("report.txt")
    XCTAssertEqual(text(at: kept), "my edit")
  }

  func testSweepRemovesUnusedUnchangedCopiesAndKeepsChangedOnes() throws {
    let recent = try XCTUnwrap(URL(string: "davs://cloud.example.com/docs/recent.txt"))
    let edited = try XCTUnwrap(URL(string: "davs://cloud.example.com/docs/edited.txt"))
    _ = try store.adopt(try download("old"), of: remote, version: version)
    _ = try store.adopt(try download("recent"), of: recent, version: version, now: twoDaysOn)
    _ = try store.adopt(try download("text"), of: edited, version: version)
    try save("my edit", to: store.fileURL(for: edited))

    store.sweep(now: twoDaysOn)

    XCTAssertFalse(sandbox.exists(store.fileURL(for: remote)), "the unused copy goes")
    XCTAssertEqual(text(at: store.fileURL(for: recent)), "recent")
    XCTAssertEqual(text(at: store.fileURL(for: edited)), "my edit", "however old the copy is")
    XCTAssertNotNil(store.record(for: edited))
    XCTAssertEqual(trashed, [], "nothing of the user's was in the way")
  }

  /// The app a file was opened in may hold it for days and save it after
  /// its unused copy was removed: the record is still there, so the save is
  /// a change to upload, not a file nobody knows.
  func testASaveAfterTheCopyWasRemovedIsStillAChange() throws {
    _ = try store.adopt(try download("old"), of: remote, version: version)
    store.sweep(now: twoDaysOn)
    let record = try XCTUnwrap(store.record(for: remote), "the record outlives the copy")
    XCTAssertEqual(store.state(of: record), .missing)

    try Data("saved later".utf8).write(to: store.fileURL(for: remote))
    guard case .changed = store.state(of: record) else {
      return XCTFail("a save into the kept folder must read as changed")
    }
    store.sweep(now: twoDaysOn.addingTimeInterval(2 * RemoteEditStore.recordKept))
    XCTAssertEqual(text(at: store.fileURL(for: remote)), "saved later")
    XCTAssertEqual(trashed, [])
  }

  /// Opened long ago, saved and uploaded since: the save counts as use.
  func testACopySavedRecentlyStaysHoweverLongAgoItWasOpened() throws {
    _ = try store.adopt(try download("text"), of: remote, version: version, now: longAgo)
    store.sweep()
    XCTAssertEqual(text(at: store.fileURL(for: remote)), "text")
    XCTAssertNotNil(store.record(for: remote))
  }

  /// An export saved beside the copy is the user's file: it stays where it
  /// is while the record does, then goes to the Trash with the folder.
  func testSweepTrashesAFolderThatHoldsOtherFiles() throws {
    _ = try store.adopt(try download("old"), of: remote, version: version)
    let export = store.folder(for: remote).appendingPathComponent("report.pdf")
    try Data("pdf".utf8).write(to: export)

    store.sweep(now: twoDaysOn)
    XCTAssertEqual(text(at: export), "pdf")
    XCTAssertEqual(trashed, [])

    store.sweep(now: twoDaysOn.addingTimeInterval(RemoteEditStore.recordKept))
    XCTAssertFalse(sandbox.exists(store.folder(for: remote)))
    XCTAssertNil(store.record(for: remote))
    let kept = sandbox.trash.appendingPathComponent(RemoteEditStore.key(for: remote))
    XCTAssertEqual(text(at: kept.appendingPathComponent("report.pdf")), "pdf")
  }

  func testSweepTrashesACopyWhoseRecordIsGoneAndClearsLeftovers() throws {
    let record = try store.adopt(try download("hello"), of: remote, version: version)
    try save("my edit", to: store.fileURL(for: remote))
    _ = try store.snapshot(of: record)  // an upload that never finished
    let key = RemoteEditStore.key(for: remote)
    try FileManager.default.removeItem(
      at: store.root.appendingPathComponent(key).appendingPathExtension("json"))

    store.sweep()

    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: store.root.path), [],
      "the folder holds only what a record explains")
    XCTAssertEqual(
      text(at: sandbox.trash.appendingPathComponent(key).appendingPathComponent("report.txt")),
      "my edit")
  }

  /// A copy may have a hidden name: a folder that holds one is not empty.
  func testSweepTrashesAHiddenCopyWhoseRecordIsGone() throws {
    let hidden = try XCTUnwrap(URL(string: "davs://cloud.example.com/docs/.env"))
    _ = try store.adopt(try download("KEY=1"), of: hidden, version: version)
    try save("KEY=2", to: store.fileURL(for: hidden))
    let key = RemoteEditStore.key(for: hidden)
    try FileManager.default.removeItem(
      at: store.root.appendingPathComponent(key).appendingPathExtension("json"))

    store.sweep()

    XCTAssertEqual(
      text(at: sandbox.trash.appendingPathComponent(key).appendingPathComponent(".env")), "KEY=2")
  }

  func testSweepForgetsARecordWhoseCopyIsGoneAfterAMonth() throws {
    _ = try store.adopt(try download("hello"), of: remote, version: version)
    try FileManager.default.removeItem(at: store.fileURL(for: remote))
    store.sweep()
    XCTAssertNotNil(store.record(for: remote))
    store.sweep(now: twoDaysOn.addingTimeInterval(RemoteEditStore.recordKept))
    XCTAssertNil(store.record(for: remote))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path), [])
  }

  // MARK: Versions

  func testVersionsDifferByETagElseBySizeAndDate() {
    let strong = RemoteVersion(etag: "\"abc\"", size: 5, modified: nil)
    XCTAssertFalse(strong.differs(from: RemoteVersion(etag: "W/\"abc\"", size: 9, modified: nil)))
    XCTAssertTrue(strong.differs(from: RemoteVersion(etag: "\"abd\"", size: 5, modified: nil)))

    let day = Date(timeIntervalSince1970: 1_700_000_000)
    let dated = RemoteVersion(etag: nil, size: 5, modified: day)
    XCTAssertFalse(dated.differs(from: dated))
    XCTAssertTrue(dated.differs(from: RemoteVersion(etag: nil, size: 6, modified: day)))
    XCTAssertTrue(
      dated.differs(from: RemoteVersion(etag: nil, size: 5, modified: day.addingTimeInterval(1))))
    // One side has an ETag, the other none: the size and date decide.
    XCTAssertFalse(dated.differs(from: RemoteVersion(etag: "\"abc\"", size: 5, modified: day)))
    XCTAssertFalse(RemoteVersion().differs(from: strong), "nothing to compare is not a change")
  }

  func testOnlyAStrongETagGoesIntoIfMatch() {
    XCTAssertEqual(RemoteVersion(etag: "\"abc\"").strongETag, "\"abc\"")
    XCTAssertNil(RemoteVersion(etag: "W/\"abc\"").strongETag)
    XCTAssertNil(RemoteVersion().strongETag)
  }
}
