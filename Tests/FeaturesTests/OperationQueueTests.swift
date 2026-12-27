import XCTest

/// Copies and moves asked for while another runs wait in line. The first
/// operation is held on its conflict sheet, so the line can be built and
/// checked without timing anything.
@MainActor
final class OperationQueueTests: XCTestCase {
  var harness: PaneHarness!
  var center: OperationCenter { harness.operations }

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Starts a copy that stops at its conflict sheet and holds the slot.
  private func holdTheSlot() async throws -> Task<CompletedRecord?, Never> {
    let file = try harness.file("held.txt")
    let destination = try harness.dir("held")
    try harness.file("held.txt", in: destination, bytes: 9)
    let center = self.center
    let held = Task { await center.run(kind: .copy, sources: [file], destination: destination) }
    let asking = await waitUntil { center.pending != nil }
    XCTAssertTrue(asking, "the first copy waits for its sheet")
    return held
  }

  /// Answers the sheet and closes it, as the sheet's binding does in a window.
  private func proceed() {
    center.pending?.decide(.proceed(resolutions: [:], mergePolicy: .skip))
    center.pending = nil
  }

  private func queue(_ kind: OperationKind, _ source: URL, into destination: URL)
    -> Task<CompletedRecord?, Never>
  {
    let center = self.center
    return Task { await center.run(kind: kind, sources: [source], destination: destination) }
  }

  private func exists(_ name: String, in folder: URL) -> Bool {
    FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
  }

  /// Quit asks only while an operation holds the slot: the process ends
  /// within seconds and would leave a part of the items under their names.
  func testQuittingWarnsOnlyWhileAnOperationRuns() async throws {
    XCTAssertNil(center.quitWarning)
    XCTAssertTrue(QuitQuestions.pending(operations: center, edits: nil) {}.isEmpty)
    let held = try await holdTheSlot()
    XCTAssertNotNil(center.quitWarning)
    let questions = QuitQuestions.pending(operations: center, edits: nil) {}
    XCTAssertEqual(questions.map(\.title), ["Quit before the operation finishes?"])
    XCTAssertEqual(questions.first?.message, center.quitWarning)
    proceed()
    _ = await held.value
    XCTAssertNil(center.quitWarning, "nothing runs, nothing is asked")
  }

  func testACopyAskedForDuringAnotherWaitsThenRuns() async throws {
    let held = try await holdTheSlot()
    let later = try harness.file("later.txt")
    let destination = try harness.dir("dst")
    let waiting = queue(.copy, later, into: destination)
    let inLine = await waitUntil { self.center.waiting.count == 1 }
    XCTAssertTrue(inLine)
    XCTAssertFalse(exists("later.txt", in: destination), "nothing runs beside the first")
    XCTAssertTrue(center.acceptsTransfer(into: destination), "Paste stays on while one waits")

    proceed()
    _ = await held.value
    let record = await waiting.value
    XCTAssertNotNil(record)
    XCTAssertTrue(exists("later.txt", in: destination))
    XCTAssertFalse(center.isRunning, "the slot is free once the line is empty")
    XCTAssertTrue(center.waiting.isEmpty)
  }

  func testTheLineRunsInTheOrderItWasAskedFor() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("dst")
    let first = try harness.file("first.txt")
    let second = try harness.file("second.txt")
    let one = queue(.copy, first, into: destination)
    _ = await waitUntil { self.center.waiting.count == 1 }
    // A copy, then a move: two copies would read the same in any order.
    let two = queue(.move, second, into: destination)
    _ = await waitUntil { self.center.waiting.count == 2 }
    XCTAssertEqual(
      center.waiting.map(\.title), [OperationKind.copy.title, OperationKind.move.title])

    proceed()
    _ = await held.value
    // The second's sheet-free run starts only after the first finished.
    _ = await one.value
    XCTAssertTrue(exists("first.txt", in: destination))
    _ = await two.value
    XCTAssertTrue(exists("second.txt", in: destination))
  }

  func testCancelAllTakesTheLineOutWithoutTouchingAFile() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("dst")
    let waiting = [
      queue(.copy, try harness.file("a.txt"), into: destination),
      queue(.move, try harness.file("b.txt"), into: destination),
    ]
    _ = await waitUntil { self.center.waiting.count == 2 }

    center.cancelAll()
    for transfer in waiting {
      let record = await transfer.value
      XCTAssertNil(record, "taken out of line")
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    XCTAssertTrue(center.claimedMoveSources.isEmpty, "the move's claim went back")
    center.dismissPending()
    _ = await held.value
    XCTAssertFalse(center.isRunning)
  }

  func testTheSameItemsCannotBeMovedTwice() async throws {
    let held = try await holdTheSlot()
    let item = try harness.file("item.txt")
    let first = try harness.dir("first")
    let second = try harness.dir("second")
    let move = queue(.move, item, into: first)
    _ = await waitUntil { self.center.waiting.count == 1 }

    let again = await center.run(kind: .move, sources: [item], destination: second)
    XCTAssertNil(again, "refused at once, not queued")
    XCTAssertEqual(center.waiting.count, 1)
    XCTAssertTrue(center.alertMessage?.contains("already being moved") ?? false)

    proceed()
    _ = await held.value
    _ = await move.value
    XCTAssertTrue(exists("item.txt", in: first))
    XCTAssertTrue(center.claimedMoveSources.isEmpty, "the claim ends with the move")
  }

  func testTheLineIsCappedAndAFullLineSaysSo() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("dst")
    var waiting: [Task<CompletedRecord?, Never>] = []
    for index in 0..<OperationCenter.maxWaiting {
      waiting.append(queue(.copy, try harness.file("f\(index).txt"), into: destination))
      _ = await waitUntil { self.center.waiting.count == index + 1 }
    }
    XCTAssertFalse(center.canQueueTransfer)
    XCTAssertFalse(center.acceptsTransfer(into: destination), "Paste and drops are off now")
    let extra = try harness.file("extra.txt")
    let refused = await center.run(kind: .copy, sources: [extra], destination: destination)
    XCTAssertNil(refused)
    XCTAssertTrue(center.alertMessage?.contains("too many") ?? false)

    center.cancelAll()
    for transfer in waiting { _ = await transfer.value }
    center.dismissPending()
    _ = await held.value
  }

  /// A job needs the slot free; refusing it must not lose the slot for the line.
  func testAJobIsRefusedWhileTransfersWaitAndTheLineStillRuns() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("dst")
    let waiting = queue(.copy, try harness.file("a.txt"), into: destination)
    _ = await waitUntil { self.center.waiting.count == 1 }

    let job = await center.runJob(title: "Upload", total: 1) { _ in 1 }
    XCTAssertNil(job, "refused: the slot is taken")
    XCTAssertTrue(center.isRunning, "and the refusal did not free it")

    proceed()
    _ = await held.value
    _ = await waiting.value
    XCTAssertTrue(exists("a.txt", in: destination))
    let after = await center.runJob(title: "Upload", total: 1) { _ in 1 }
    XCTAssertEqual(after, 1, "free again once the line is done")
  }

  func testAWaitingCopyWhoseFolderVanishedSaysSo() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("gone")
    let waiting = queue(.copy, try harness.file("a.txt"), into: destination)
    _ = await waitUntil { self.center.waiting.count == 1 }
    try FileManager.default.removeItem(at: destination)  // deleted outside Ocelot meanwhile

    proceed()
    _ = await held.value
    let record = await waiting.value
    XCTAssertNil(record, "nothing to do")
    XCTAssertTrue(center.alertMessage?.contains("no longer exists") ?? false)
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "not re-created")
  }

  func testAWaitingCopyWhoseSourceVanishedSaysSo() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("dst")
    let source = try harness.file("a.txt")
    let waiting = queue(.copy, source, into: destination)
    _ = await waitUntil { self.center.waiting.count == 1 }
    try FileManager.default.removeItem(at: source)

    proceed()
    _ = await held.value
    let record = await waiting.value
    XCTAssertNil(record)
    XCTAssertTrue(center.alertMessage?.contains("a.txt") ?? false, "the alert names the item")
  }

  func testAFileThatAppearedAtTheTargetWhileWaitingIsAConflict() async throws {
    let held = try await holdTheSlot()
    let destination = try harness.dir("dst")
    let waiting = queue(.copy, try harness.file("a.txt", bytes: 5), into: destination)
    _ = await waitUntil { self.center.waiting.count == 1 }
    try harness.file("a.txt", in: destination, bytes: 2)  // written by another app meanwhile

    proceed()
    _ = await held.value
    let asked = await waitUntil { self.center.pending != nil }
    XCTAssertTrue(asked, "its scan ran at its turn and found the clash")
    center.dismissPending()
    _ = await waiting.value
    let size =
      try FileManager.default.attributesOfItem(
        atPath: destination.appendingPathComponent("a.txt").path)[.size] as? Int
    XCTAssertEqual(size, 2, "the other app's file is untouched")
  }
}
