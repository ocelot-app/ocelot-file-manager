import AppKit
import XCTest

/// Files opened from an archive and saved by another app: one question per
/// file, the archive written only on the user's word, and the changed copy
/// never dropped without an answer.
@MainActor
final class ArchiveEditsTests: XCTestCase {
  /// What the user was asked, and what they answer.
  @MainActor
  final class User {
    var updateQuestions: [ArchiveEdits.UpdateQuestion] = []
    var saveQuestions: [ArchiveEdits.SaveQuestion] = []
    var folderRequests: [String] = []
    var updates = ChoiceAlert.Answer.confirmed
    var saves = ChoiceAlert.Answer.confirmed
    /// Runs while the question about an update is open.
    var whileAsked: (() async -> Void)?
    var folder: URL?
  }

  var harness: PaneHarness!
  var store: ArchiveEditStore!
  var user: User!
  var edits: ArchiveEdits!
  var pane: PaneModel!
  var zip: URL!
  var notices: [String] = []
  var reloaded: [URL] = []

  override func setUp() async throws {
    harness = try PaneHarness()
    let src = try harness.dir("src")
    try Data("AAAAA".utf8).write(to: src.appendingPathComponent("a.txt"))
    try Data("notes".utf8).write(to: src.appendingPathComponent("notes.md"))
    try Data("deep".utf8).write(to: try harness.dir("sub", in: src).appendingPathComponent("c.txt"))
    zip = try harness.zip(src, as: "x.zip")
    store = ArchiveEditStore(root: harness.root.appendingPathComponent("ArchiveFiles"))
    user = User()
    edits = makeEdits()
    pane = await harness.pane()
    pane.archiveEdits = edits
  }

  override func tearDown() {
    edits.retire()
    harness.tearDown()
  }

  /// A fresh model on the same folder: what a relaunch finds.
  private func makeEdits() -> ArchiveEdits {
    let user: User = user
    let edits = ArchiveEdits(
      store: store,
      prompts: ArchiveEdits.Prompts(
        update: { question in
          user.updateQuestions.append(question)
          await user.whileAsked?()
          return user.updates
        },
        save: { question in
          user.saveQuestions.append(question)
          return user.saves
        },
        chooseFolder: { reason in
          user.folderRequests.append(reason)
          return user.folder
        }))
    edits.timing = .fast
    edits.notify = { [weak self] in self?.notices.append($0) }
    edits.archiveChanged = { [weak self] in self?.reloaded.append($0) }
    return edits
  }

  /// What Open hands to another app.
  private func open(_ innerPath: String, in archive: URL? = nil) async throws -> URL {
    let entry = ArchiveURL.url(archiveFile: archive ?? zip, innerPath: innerPath)
    let locals = try await pane.localURLs(for: [entry], editing: true, retry: {})
    return try XCTUnwrap(locals?.first)
  }

  /// The other app saves, and the watch reports it.
  private func save(_ text: String, into file: URL) async throws {
    try Data(text.utf8).write(to: file, options: .atomic)
    await edits.check()
  }

  private func content(of innerPath: String, in archive: URL? = nil) throws -> String? {
    let file = archive ?? zip!
    let reader = try ArchiveReaders.open(file).reader
    let index = ArchiveIndex(rawEntries: try reader.readEntries())
    guard let entry = index.entry(at: innerPath) else { return nil }
    let out = harness.root.appendingPathComponent("read-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: out) }
    try reader.extract(entry, to: out, password: nil, progress: { _ in })
    return try String(contentsOf: out, encoding: .utf8)
  }

  private func waitForContent(_ text: String, of innerPath: String, in archive: URL? = nil) async
    -> Bool
  {
    await waitUntil { (try? self.content(of: innerPath, in: archive)) == text }
  }

  /// Long enough for a question that must not come to have come.
  private func quietTime() async {
    try? await Task.sleep(for: .milliseconds(300))
    await edits.check()
    await edits.idle()
  }

  // MARK: The question

  func testSavesInARowAskOnce() async throws {
    let local = try await open("a.txt")
    XCTAssertTrue(local.path.hasPrefix(store.root.path), "the copy lives in the store")
    try await save("first", into: local)
    try await save("second", into: local)
    try await save("third save", into: local)
    let updated = await waitForContent("third save", of: "a.txt")
    XCTAssertTrue(updated)
    await edits.idle()
    XCTAssertEqual(
      user.updateQuestions,
      [ArchiveEdits.UpdateQuestion(name: "a.txt", archiveName: "x.zip")])
    XCTAssertEqual(try content(of: "notes.md"), "notes")
    XCTAssertEqual(try content(of: "sub/c.txt"), "deep")
    XCTAssertEqual(reloaded.map(\.path), [zip.path])
    XCTAssertEqual(notices.count, 1)
  }

  func testLaterSavesGoInWithoutAQuestion() async throws {
    let local = try await open("a.txt")
    try await save("first save", into: local)
    let first = await waitForContent("first save", of: "a.txt")
    XCTAssertTrue(first)
    await edits.idle()
    try await save("second save", into: local)
    let second = await waitForContent("second save", of: "a.txt")
    XCTAssertTrue(second)
    await edits.idle()
    XCTAssertEqual(user.updateQuestions.count, 1)
    XCTAssertEqual(notices.count, 2)
    // Until Ocelot quits: the next launch asks again.
    edits.retire()
    edits = makeEdits()
    await edits.start()
    try await save("after a relaunch", into: local)
    let third = await waitForContent("after a relaunch", of: "a.txt")
    XCTAssertTrue(third)
    XCTAssertEqual(user.updateQuestions.count, 2)
  }

  func testDontUpdateAsksNothingUntilOpenedAgain() async throws {
    user.updates = .refused
    let before = try Data(contentsOf: zip)
    let local = try await open("a.txt")
    try await save("edits to give up", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    await edits.idle()
    try await save("more of them", into: local)
    await quietTime()
    XCTAssertEqual(user.updateQuestions.count, 1)
    XCTAssertEqual(try Data(contentsOf: zip), before)
    XCTAssertTrue(user.saveQuestions.isEmpty)
    // Opened from the archive again: the later save is there, with a question.
    let again = try await open("a.txt")
    XCTAssertEqual(try String(contentsOf: again, encoding: .utf8), "more of them")
    let askedAgain = await waitUntil { self.user.updateQuestions.count == 2 }
    XCTAssertTrue(askedAgain)
    await edits.idle()
    // Given up as well: now the archive's content, and a question for a new save.
    let fresh = try await open("a.txt")
    XCTAssertEqual(try String(contentsOf: fresh, encoding: .utf8), "AAAAA")
    user.updates = .confirmed
    try await save("kept this time", into: fresh)
    let updated = await waitForContent("kept this time", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertEqual(user.updateQuestions.count, 3)
  }

  func testASaveAfterDontUpdateIsAskedAboutAtTheNextLaunch() async throws {
    user.updates = .refused
    let local = try await open("a.txt")
    try await save("edits to give up", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    await edits.idle()
    edits.retire()
    edits = makeEdits()
    await edits.start()
    await edits.idle()
    XCTAssertEqual(user.updateQuestions.count, 1, "the save given up is not asked about again")
    edits.retire()
    try Data("later work".utf8).write(to: local)
    user.updates = .confirmed
    edits = makeEdits()
    await edits.start()
    let updated = await waitForContent("later work", of: "a.txt")
    XCTAssertTrue(updated)
  }

  func testAChangeFoundAtLaunchIsAsked() async throws {
    let local = try await open("a.txt")
    // Saved while Ocelot was closed: nothing saw it.
    edits.retire()
    try Data("saved while closed".utf8).write(to: local)
    XCTAssertTrue(user.updateQuestions.isEmpty)
    edits = makeEdits()
    await edits.start()
    let updated = await waitForContent("saved while closed", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertEqual(user.updateQuestions.count, 1)
  }

  func testOpeningAgainReusesTheCopy() async throws {
    let first = try await open("a.txt")
    let second = try await open("a.txt")
    XCTAssertEqual(first, second)
    XCTAssertEqual(store.records().count, 1)
    // Changed, and nobody was asked yet: Open hands out the changed copy and asks.
    try Data("unanswered".utf8).write(to: first)
    let third = try await open("a.txt")
    XCTAssertEqual(try String(contentsOf: third, encoding: .utf8), "unanswered")
    let updated = await waitForContent("unanswered", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertEqual(user.updateQuestions.count, 1)
  }

  // MARK: Several files

  func testTwoFilesOfOneArchive() async throws {
    let text = try await open("a.txt")
    let notes = try await open("notes.md")
    XCTAssertNotEqual(text.deletingLastPathComponent(), notes.deletingLastPathComponent())
    try Data("new text".utf8).write(to: text)
    try await save("new notes", into: notes)
    let both = await waitUntil {
      (try? self.content(of: "a.txt")) == "new text"
        && (try? self.content(of: "notes.md")) == "new notes"
    }
    XCTAssertTrue(both)
    await edits.idle()
    XCTAssertEqual(Set(user.updateQuestions.map(\.name)), ["a.txt", "notes.md"])
    XCTAssertEqual(try content(of: "sub/c.txt"), "deep")
    XCTAssertTrue(user.saveQuestions.isEmpty)
  }

  func testTwoArchives() async throws {
    let other = try harness.zip(harness.root.appendingPathComponent("src"), as: "other.zip")
    let first = try await open("a.txt")
    let second = try await open("a.txt", in: other)
    XCTAssertNotEqual(first, second)
    try Data("for x".utf8).write(to: first)
    try await save("for other", into: second)
    let one = await waitForContent("for x", of: "a.txt")
    let two = await waitForContent("for other", of: "a.txt", in: other)
    XCTAssertTrue(one && two)
    XCTAssertEqual(Set(user.updateQuestions.map(\.archiveName)), ["x.zip", "other.zip"])
  }

  func testASaveDuringTheUpdateGoesInNext() async throws {
    let local = try await open("a.txt")
    let once = TestFlag()
    edits.updater.afterBuild = {
      // The app saves again while the archive is being written.
      if once.set() { try? Data("saved meanwhile".utf8).write(to: local, options: .atomic) }
    }
    try await save("first", into: local)
    let updated = await waitForContent("saved meanwhile", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertEqual(user.updateQuestions.count, 1)
  }

  // MARK: What is not watched

  func testOnlyFilesOpenedForEditingAreWatched() async throws {
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "a.txt")
    // Quick Look, Copy and drag take the extraction itself.
    let looked = try await pane.localURLs(for: [entry], retry: {})
    let extraction = try XCTUnwrap(looked?.first)
    XCTAssertFalse(extraction.path.hasPrefix(store.root.path))
    XCTAssertTrue(store.records().isEmpty)
    try Data("EDIT!".utf8).write(to: extraction)
    await quietTime()
    XCTAssertTrue(user.updateQuestions.isEmpty)
    // A folder opened from the archive is the extraction too.
    let folder = ArchiveURL.url(archiveFile: zip, innerPath: "sub")
    let opened = try await pane.localURLs(for: [folder], editing: true, retry: {})
    XCTAssertFalse(try XCTUnwrap(opened?.first).path.hasPrefix(store.root.path))
    XCTAssertTrue(store.records().isEmpty)
  }

  func testFilesBesideTheCopyStayOutOfTheArchive() async throws {
    let before = try Data(contentsOf: zip)
    let local = try await open("a.txt")
    // A lock file and an export an app writes next to the document.
    let folder = local.deletingLastPathComponent()
    try Data("lock".utf8).write(to: folder.appendingPathComponent("~$a.txt"))
    try Data("export".utf8).write(to: folder.appendingPathComponent("a.pdf"))
    await quietTime()
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertEqual(try Data(contentsOf: zip), before)
  }

  func testADeletedCopyAsksNothing() async throws {
    let local = try await open("a.txt")
    try FileManager.default.removeItem(at: local)
    await quietTime()
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertEqual(try content(of: "a.txt"), "AAAAA")
  }

  // MARK: The archive cannot be updated

  func testAnEncryptedArchiveOffersToSaveBeside() async throws {
    let locked = try harness.zip(
      harness.root.appendingPathComponent("src"), as: "locked.zip", password: "pw")
    harness.archives.setPassword("pw", for: locked)
    let before = try Data(contentsOf: locked)
    // A file of that name is in the archive's folder already.
    let taken = try harness.file("a.txt", bytes: 3)
    let local = try await open("a.txt", in: locked)
    try await save("my changes", into: local)
    let saved = harness.root.appendingPathComponent("a 2.txt")
    let done = await waitUntil { FileManager.default.fileExists(atPath: saved.path) }
    XCTAssertTrue(done)
    await edits.idle()
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "my changes")
    XCTAssertEqual(try Data(contentsOf: taken), Data(repeating: 0x41, count: 3))
    XCTAssertEqual(try Data(contentsOf: locked), before, "nothing unencrypted went in")
    XCTAssertTrue(user.updateQuestions.isEmpty, "Update was never offered")
    XCTAssertEqual(user.saveQuestions.count, 1)
    XCTAssertEqual(
      user.saveQuestions.first?.reason, ArchiveUpdateError.encrypted.errorDescription)
    XCTAssertEqual(notices.count, 1)
    // The save is settled: nothing more is asked about it.
    await quietTime()
    XCTAssertEqual(user.saveQuestions.count, 1)
  }

  func testCannotUpdateAndNotSaved() async throws {
    user.saves = .refused
    let locked = try harness.zip(
      harness.root.appendingPathComponent("src"), as: "locked.zip", password: "pw")
    harness.archives.setPassword("pw", for: locked)
    let local = try await open("a.txt", in: locked)
    try await save("given up", into: local)
    let asked = await waitUntil { self.user.saveQuestions.count == 1 }
    XCTAssertTrue(asked)
    await quietTime()
    XCTAssertEqual(user.saveQuestions.count, 1)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("a.txt").path))
    XCTAssertNotNil(store.records().first?.declinedSave)
    // The copy itself is still there until the cleanup of a later launch.
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "given up")
  }

  func testAChangedArchiveOffersToSave() async throws {
    let local = try await open("a.txt")
    // Somebody writes the archive again, with another a.txt.
    let src = harness.root.appendingPathComponent("src")
    try Data("somebody else's text".utf8).write(to: src.appendingPathComponent("a.txt"))
    try FileManager.default.removeItem(at: zip)
    _ = try harness.zip(src, as: "x.zip")
    try await save("my changes", into: local)
    let saved = harness.root.appendingPathComponent("a.txt")
    let done = await waitUntil { FileManager.default.fileExists(atPath: saved.path) }
    XCTAssertTrue(done)
    XCTAssertEqual(
      user.saveQuestions.first?.reason, ArchiveUpdateError.entryChanged.errorDescription)
    XCTAssertEqual(try content(of: "a.txt"), "somebody else's text")
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "my changes")
  }

  func testSaveAsksForAFolderWhenTheArchivesFolderIsGone() async throws {
    let box = try harness.dir("box")
    let boxed = box.appendingPathComponent("x.zip")
    try FileManager.default.moveItem(at: zip, to: boxed)
    let local = try await open("a.txt", in: boxed)
    try FileManager.default.removeItem(at: box)
    // No folder chosen: the copy stays, and nothing was lost.
    try await save("my changes", into: local)
    let asked = await waitUntil { self.user.folderRequests.count == 1 }
    XCTAssertTrue(asked)
    await edits.idle()
    XCTAssertEqual(
      user.saveQuestions.first?.reason, ArchiveUpdateError.archiveMissing.errorDescription)
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "my changes")
    XCTAssertNil(try XCTUnwrap(store.records().first).declinedSave)
    await quietTime()
    XCTAssertEqual(user.saveQuestions.count, 1, "not asked again before the next launch")
    // The next launch asks again; this time a folder is chosen.
    edits.retire()
    edits = makeEdits()
    user.folder = try harness.dir("elsewhere")
    await edits.start()
    let saved = harness.root.appendingPathComponent("elsewhere/a.txt")
    let done = await waitUntil { FileManager.default.fileExists(atPath: saved.path) }
    XCTAssertTrue(done)
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "my changes")
    XCTAssertEqual(user.saveQuestions.count, 2)
  }

  func testAProbeThatHangsIsNotAvailable() async throws {
    let local = try await open("a.txt")
    let before = try Data(contentsOf: zip)
    // The archive's volume does not answer.
    edits.probe = { _ in Thread.sleep(forTimeInterval: 3) }
    edits.probeTimeout = .milliseconds(50)
    let started = ContinuousClock.now
    try await save("my changes", into: local)
    let asked = await waitUntil { self.user.saveQuestions.count == 1 }
    XCTAssertTrue(asked)
    XCTAssertLessThan(
      ContinuousClock.now - started, .seconds(2), "the question did not wait for it")
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertEqual(try Data(contentsOf: zip), before)
  }

  /// An app that saves by itself every few minutes must not make a
  /// question and a numbered file of every save.
  func testLaterSavesGoIntoTheFileSavedBeside() async throws {
    let locked = try lockedZip()
    let local = try await open("a.txt", in: locked)
    let saved = harness.root.appendingPathComponent("a.txt")
    for text in ["first", "second save", "third save of the file"] {
      try await save(text, into: local)
      let landed = await waitUntil { (try? String(contentsOf: saved, encoding: .utf8)) == text }
      XCTAssertTrue(landed, text)
      await edits.idle()
    }
    XCTAssertEqual(user.saveQuestions.count, 1)
    // The user went on in that file: it is theirs, and the next save asks.
    try Data("the user's own work".utf8).write(to: saved)
    try await save("fourth", into: local)
    let second = harness.root.appendingPathComponent("a 2.txt")
    let done = await waitUntil { FileManager.default.fileExists(atPath: second.path) }
    XCTAssertTrue(done)
    await edits.idle()
    XCTAssertEqual(user.saveQuestions.count, 2)
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "the user's own work")
  }

  /// Every save looks at the archive again: once it can be updated, the user
  /// is asked about the archive, and the file made beside it is left alone.
  func testAnArchiveThatLostItsPasswordIsOfferedTheNextSave() async throws {
    let locked = try lockedZip()
    let local = try await open("a.txt", in: locked)
    let saved = harness.root.appendingPathComponent("a.txt")
    try await save("first", into: local)
    let landed = await waitUntil { (try? String(contentsOf: saved, encoding: .utf8)) == "first" }
    XCTAssertTrue(landed)
    await edits.idle()
    XCTAssertTrue(user.updateQuestions.isEmpty)

    try FileManager.default.removeItem(at: locked)
    _ = try harness.zip(harness.root.appendingPathComponent("src"), as: "locked.zip")
    for text in ["second save", "third save of the file"] {
      try await save(text, into: local)
      let updated = await waitForContent(text, of: "a.txt", in: locked)
      XCTAssertTrue(updated, text)
      await edits.idle()
    }
    XCTAssertEqual(user.updateQuestions.count, 1)
    XCTAssertEqual(user.saveQuestions.count, 1)
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "first")
  }

  /// Opened from the archive again: other work, which must not replace the earlier.
  func testAFreshCopyDoesNotReplaceTheFileSavedBeside() async throws {
    let locked = try lockedZip()
    let local = try await open("a.txt", in: locked)
    try await save("yesterday's work", into: local)
    let saved = harness.root.appendingPathComponent("a.txt")
    let done = await waitUntil { FileManager.default.fileExists(atPath: saved.path) }
    XCTAssertTrue(done)
    await edits.idle()
    let again = try await open("a.txt", in: locked)
    XCTAssertEqual(try String(contentsOf: again, encoding: .utf8), "AAAAA")
    try await save("today's work", into: again)
    let second = harness.root.appendingPathComponent("a 2.txt")
    let other = await waitUntil { FileManager.default.fileExists(atPath: second.path) }
    XCTAssertTrue(other)
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "yesterday's work")
    XCTAssertEqual(user.saveQuestions.count, 2)
  }

  private func lockedZip() throws -> URL {
    let locked = try harness.zip(
      harness.root.appendingPathComponent("src"), as: "locked.zip", password: "pw")
    harness.archives.setPassword("pw", for: locked)
    return locked
  }

  // MARK: One file does not hold up another

  func testAnOpenQuestionDoesNotHoldAnUpdate() async throws {
    let text = try await open("a.txt")
    try await save("first", into: text)
    let first = await waitForContent("first", of: "a.txt")
    XCTAssertTrue(first)
    await edits.idle()
    // The question about the other file stays open.
    let answer = TestFlag()
    user.whileAsked = {
      while !answer.isSet { try? await Task.sleep(for: .milliseconds(5)) }
    }
    let notes = try await open("notes.md")
    try await save("new notes", into: notes)
    let asked = await waitUntil { self.user.updateQuestions.count == 2 }
    XCTAssertTrue(asked)
    try await save("second", into: text)
    let second = await waitForContent("second", of: "a.txt")
    XCTAssertTrue(second, "the update did not wait for the answer")
    XCTAssertEqual(try content(of: "notes.md"), "notes")
    _ = answer.set()
    let both = await waitForContent("new notes", of: "notes.md")
    XCTAssertTrue(both)
    XCTAssertEqual(try content(of: "a.txt"), "second")
    XCTAssertEqual(user.updateQuestions.count, 2)
  }

  func testQuestionsComeOneAtATime() async throws {
    var open = 0
    var most = 0
    user.whileAsked = {
      open += 1
      most = max(most, open)
      try? await Task.sleep(for: .milliseconds(50))
      open -= 1
    }
    let text = try await self.open("a.txt")
    let notes = try await self.open("notes.md")
    let deep = try await self.open("sub/c.txt")
    for file in [text, notes, deep] { try Data("changed".utf8).write(to: file) }
    await edits.check()
    let all = await waitUntil {
      ["a.txt", "notes.md", "sub/c.txt"].allSatisfy { (try? self.content(of: $0)) == "changed" }
    }
    XCTAssertTrue(all)
    XCTAssertEqual(user.updateQuestions.count, 3)
    XCTAssertEqual(most, 1)
  }

  func testAnArchiveThatHangsHoldsUpNothingElse() async throws {
    let other = try harness.zip(harness.root.appendingPathComponent("src"), as: "other.zip")
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let slow = other.path
    edits.probe = { archive in if archive.path == slow { release.wait() } }
    edits.probeTimeout = .seconds(60)
    let stuck = try await open("a.txt", in: other)
    try await save("waits", into: stuck)
    try? await Task.sleep(for: .milliseconds(100))
    let local = try await open("a.txt")
    try await save("goes in", into: local)
    let updated = await waitForContent("goes in", of: "a.txt")
    XCTAssertTrue(updated)
  }

  // MARK: Signed archives

  func testASignedJarOffersToSaveBeside() async throws {
    let src = harness.root.appendingPathComponent("src")
    let meta = try harness.dir("META-INF", in: src)
    try Data("Signature-Version: 1.0\n".utf8).write(to: meta.appendingPathComponent("APP.SF"))
    let jar = try harness.zip(src, as: "app.jar")
    let before = try Data(contentsOf: jar)
    let local = try await open("a.txt", in: jar)
    try await save("patched", into: local)
    let saved = harness.root.appendingPathComponent("a.txt")
    let done = await waitUntil { FileManager.default.fileExists(atPath: saved.path) }
    XCTAssertTrue(done)
    await edits.idle()
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "patched")
    XCTAssertEqual(try Data(contentsOf: jar), before)
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertEqual(
      user.saveQuestions.map(\.reason), [ArchiveUpdateError.signed.errorDescription])
  }

  // MARK: No answer

  /// The window under the question closed, or Ocelot quit: that is not
  /// "Don't Update", and the changes are still owed a question.
  func testAQuestionWithoutAnAnswerIsAskedAgain() async throws {
    user.updates = .none
    let before = try Data(contentsOf: zip)
    let local = try await open("a.txt")
    try await save("no answer yet", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    await quietTime()
    XCTAssertEqual(user.updateQuestions.count, 1, "not again and again")
    XCTAssertNil(try XCTUnwrap(store.records().first).declinedSave)
    XCTAssertEqual(try Data(contentsOf: zip), before)
    // The next save asks; so does the next launch.
    try await save("no answer to this either", into: local)
    let again = await waitUntil { self.user.updateQuestions.count == 2 }
    XCTAssertTrue(again)
    await edits.idle()
    edits.retire()
    edits = makeEdits()
    user.updates = .confirmed
    await edits.start()
    let updated = await waitForContent("no answer to this either", of: "a.txt")
    XCTAssertTrue(updated)
  }

  func testASaveQuestionWithoutAnAnswerKeepsTheChanges() async throws {
    user.saves = .none
    let locked = try harness.zip(
      harness.root.appendingPathComponent("src"), as: "locked.zip", password: "pw")
    harness.archives.setPassword("pw", for: locked)
    let local = try await open("a.txt", in: locked)
    try await save("my changes", into: local)
    let asked = await waitUntil { self.user.saveQuestions.count == 1 }
    XCTAssertTrue(asked)
    await quietTime()
    XCTAssertEqual(user.saveQuestions.count, 1)
    XCTAssertNil(try XCTUnwrap(store.records().first).declinedSave)
    XCTAssertTrue(user.folderRequests.isEmpty)
  }

  /// AppKit never calls the handler of a sheet whose window the app closed.
  func testAWindowThatClosesEndsTheWaitForItsSheet() async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let response = await SheetAnswer.wait(on: window) { _ in
      DispatchQueue.main.async { window.close() }
    }
    XCTAssertEqual(response, .abort)
    let answered = await SheetAnswer.wait(on: window) { ended in
      ended(.OK)
      ended(.cancel)
    }
    XCTAssertEqual(answered, .OK)
  }

  func testOnlyTheSecondButtonRefuses() {
    XCTAssertEqual(ChoiceAlert.answer(for: .alertFirstButtonReturn), .confirmed)
    XCTAssertEqual(ChoiceAlert.answer(for: .alertSecondButtonReturn), .refused)
    for response: NSApplication.ModalResponse in [.abort, .stop, .cancel, .continue] {
      XCTAssertEqual(ChoiceAlert.answer(for: response), ChoiceAlert.Answer.none)
    }
  }

  // MARK: Nothing to ask

  /// An app may write a file it did not change.
  func testASaveWithoutAChangeAsksNothing() async throws {
    let before = try Data(contentsOf: zip)
    let local = try await open("a.txt")
    try await save("AAAAA", into: local)
    let settled = await waitUntil {
      self.store.records().first.map { self.store.state(of: $0) } == .unchanged
    }
    XCTAssertTrue(settled)
    await quietTime()
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertTrue(user.saveQuestions.isEmpty)
    XCTAssertEqual(try Data(contentsOf: zip), before)
  }

  /// Ocelot ended after the archive was written and before that was noted:
  /// the record still names the old entry.
  func testAnUpdateThatWasNotNotedIsNotAskedAbout() async throws {
    let local = try await open("a.txt")
    let record = try XCTUnwrap(store.records().first)
    edits.retire()
    try Data("already in".utf8).write(to: local)
    _ = try ArchiveUpdater().update(
      .init(archive: zip, entryPath: "a.txt", expected: record.entry, file: local))
    edits = makeEdits()
    await edits.start()
    await quietTime()
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertTrue(user.saveQuestions.isEmpty)
    // The next real change goes in: the record names the new entry.
    try await save("one more", into: local)
    let updated = await waitForContent("one more", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertTrue(user.saveQuestions.isEmpty)
  }

  func testAnArchiveOnADiskThatIsNotConnected() async throws {
    let absent = "/Volumes/\(UUID().uuidString)/x.zip"
    XCTAssertTrue(ArchiveEdits.isOnAbsentDisk(absent))
    XCTAssertFalse(ArchiveEdits.isOnAbsentDisk(zip.path))
    XCTAssertFalse(ArchiveEdits.isOnAbsentDisk("/Volumes"))
    let entry = ArchiveEntry(
      path: "a.txt", isDirectory: false, size: 1, modified: Date(), locator: .tar(dataOffset: 0))
    let copy = try store.adopt(
      try harness.file("taken-out.txt"), archive: URL(fileURLWithPath: absent), entry: entry)
    try Data("changed long ago".utf8).write(to: copy.file)
    edits.retire()
    edits = makeEdits()
    await edits.start()
    await quietTime()
    XCTAssertTrue(user.saveQuestions.isEmpty, "the disk may come back")
    let disk = try XCTUnwrap(ArchiveEdits.diskName(of: absent))
    XCTAssertEqual(notices, [ArchiveEdits.waitingForDiskText(disk)], "but the user knows")
    // Another disk was connected: still nothing to ask.
    await edits.diskConnected()
    await quietTime()
    XCTAssertTrue(user.saveQuestions.isEmpty)
    XCTAssertEqual(try String(contentsOf: copy.file, encoding: .utf8), "changed long ago")
    // Saved while the disk is away: now there is something to say.
    try await save("changed again", into: copy.file)
    let asked = await waitUntil { self.user.saveQuestions.count == 1 }
    XCTAssertTrue(asked)
  }

  /// ⌘Q closed the question, and then the user chose to stay.
  func testACancelledQuitAsksAgain() async throws {
    user.updates = .none
    let local = try await open("a.txt")
    try await save("still here", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    await edits.idle()
    user.updates = .confirmed
    await edits.quitCancelled()
    let updated = await waitForContent("still here", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertEqual(user.updateQuestions.count, 2)
  }

  // MARK: Stopping

  /// Quitting while the archive is looked for: that is no reason to say
  /// that it cannot be updated.
  func testRetireDuringTheProbeAsksNothing() async throws {
    let reached = TestFlag()
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    edits.probe = { _ in
      _ = reached.set()
      release.wait()
    }
    let local = try await open("a.txt")
    try await save("kept", into: local)
    let probing = await waitUntil { reached.isSet }
    XCTAssertTrue(probing)
    edits.retire()
    await edits.idle()
    XCTAssertTrue(user.saveQuestions.isEmpty)
    XCTAssertTrue(user.updateQuestions.isEmpty)
    XCTAssertNil(try XCTUnwrap(store.records().first).declinedSave)
  }

  func testRetireCancelsARunningUpdate() async throws {
    let before = try Data(contentsOf: zip)
    let local = try await open("a.txt")
    let reached = TestFlag()
    let release = DispatchSemaphore(value: 0)
    edits.updater.afterBuild = {
      _ = reached.set()
      release.wait()
    }
    try await save("never lands", into: local)
    let building = await waitUntil { reached.isSet }
    XCTAssertTrue(building)
    edits.retire()
    release.signal()
    await edits.idle()
    XCTAssertEqual(try Data(contentsOf: zip), before)
    let names = try FileManager.default.contentsOfDirectory(atPath: harness.root.path)
    XCTAssertEqual(names.filter { $0.hasPrefix(".ocelot-") }, [])
    // The copy keeps the changes for the next launch.
    XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "never lands")
    XCTAssertNil(try XCTUnwrap(store.records().first).declinedSave)
  }

  /// Quitting with the question open: a click that comes after it changes nothing.
  func testAnAnswerAfterRetireStartsNothing() async throws {
    let before = try Data(contentsOf: zip)
    user.whileAsked = { [weak self] in self?.edits.retire() }
    let local = try await open("a.txt")
    try await save("too late", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    await edits.idle()
    XCTAssertEqual(try Data(contentsOf: zip), before)
    XCTAssertNil(try XCTUnwrap(store.records().first).declinedSave)
  }

  /// Quitting must not wait for a question nobody answers.
  func testUpdateEndedDoesNotWaitForAQuestion() async throws {
    let answer = TestFlag()
    user.whileAsked = {
      while !answer.isSet { try? await Task.sleep(for: .milliseconds(5)) }
    }
    let local = try await open("a.txt")
    try await save("unanswered", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    edits.retire()
    let started = ContinuousClock.now
    await edits.writingEnded()
    XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
    _ = answer.set()
    await edits.idle()
  }

  // MARK: Through the operation centre, as the app runs it

  private func runVisibly() {
    edits.runVisibly = { [harness] title, work in
      await harness?.operations.runArchiveUpdate(title: title, work)
    }
  }

  func testRetireCancelsAnUpdateTheUserSees() async throws {
    runVisibly()
    let before = try Data(contentsOf: zip)
    let local = try await open("a.txt")
    let reached = TestFlag()
    let release = DispatchSemaphore(value: 0)
    edits.updater.afterBuild = {
      _ = reached.set()
      release.wait()
    }
    try await save("never lands", into: local)
    let building = await waitUntil { reached.isSet }
    XCTAssertTrue(building)
    edits.retire()
    release.signal()
    await edits.writingEnded()
    XCTAssertEqual(try Data(contentsOf: zip), before)
    let names = try FileManager.default.contentsOfDirectory(atPath: harness.root.path)
    XCTAssertEqual(names.filter { $0.hasPrefix(".ocelot-") }, [])
    await edits.idle()
    XCTAssertFalse(harness.operations.isRunning)
  }

  func testAnUpdateWaitsForARunningOperation() async throws {
    runVisibly()
    let before = try Data(contentsOf: zip)
    // A copy held on its conflict sheet has the slot.
    let file = try harness.file("held.txt")
    let destination = try harness.dir("held")
    try harness.file("held.txt", in: destination, bytes: 9)
    let center = harness.operations
    let held = Task { await center.run(kind: .copy, sources: [file], destination: destination) }
    let holding = await waitUntil { center.pending != nil }
    XCTAssertTrue(holding)
    let local = try await open("a.txt")
    try await save("after the copy", into: local)
    let asked = await waitUntil { self.user.updateQuestions.count == 1 }
    XCTAssertTrue(asked)
    try? await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(try Data(contentsOf: zip), before)
    center.pending?.decide(.proceed(resolutions: [:], mergePolicy: .skip))
    center.pending = nil
    _ = await held.value
    let updated = await waitForContent("after the copy", of: "a.txt")
    XCTAssertTrue(updated)
    XCTAssertEqual(user.updateQuestions.count, 1)
    XCTAssertTrue(user.saveQuestions.isEmpty)
  }
}

/// Set once from any thread.
final class TestFlag: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var value = false

  /// True for the caller that set it.
  func set() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if value { return false }
    value = true
    return true
  }

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
