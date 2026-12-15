import XCTest

/// A copy or an extraction that does not fit says so before writing anything.
@MainActor
final class SpaceShortfallTests: XCTestCase {
  var harness: PaneHarness!

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// The harness folder clones every copy; these answers stand for a disk
  /// that does not, with `free` bytes left.
  private func diskWithRoom(_ free: Int64) {
    harness.operations.volumeSpace = VolumeSpace(available: { _ in free }, clones: { _ in false })
  }

  func testACopyThatDoesNotFitWritesNothingAndSaysHowMuchIsMissing() async throws {
    let source = try harness.file("big.bin", bytes: 100_000)
    let destination = try harness.dir("dst")
    diskWithRoom(10_000)
    let record = await harness.operations.run(
      kind: .copy, sources: [source], destination: destination)
    XCTAssertNil(record)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    let message = try XCTUnwrap(harness.operations.alertMessage)
    XCTAssertTrue(message.contains(Formatters.byteCount(10_000)), message)
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the source is untouched")
  }

  func testACopyThatFitsRuns() async throws {
    let source = try harness.file("big.bin", bytes: 100_000)
    let destination = try harness.dir("dst")
    diskWithRoom(1 << 30)
    let record = await harness.operations.run(
      kind: .copy, sources: [source], destination: destination)
    XCTAssertNotNil(record)
    XCTAssertNil(harness.operations.alertMessage)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: destination.appendingPathComponent("big.bin").path))
  }

  func testAnExtractionThatDoesNotFitMakesNoFolder() async throws {
    let source = try harness.dir("src")
    try harness.file("a.txt", in: source, bytes: 50_000)
    let zip = try harness.zip(source, as: "x.zip")
    diskWithRoom(1_000)
    let pane = await harness.pane()
    pane.selection = [zip.path]
    pane.extractSelectionHere()
    let refused = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(refused)
    XCTAssertTrue(
      pane.alertMessage?.contains(Formatters.byteCount(1_000)) ?? false, pane.alertMessage ?? "")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("x").path),
      "no folder is made for it")
  }
}
