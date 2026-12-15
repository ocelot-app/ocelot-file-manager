import XCTest

final class SpaceCheckTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private func space(free: Int64?, clones: Bool = false) -> VolumeSpace {
    VolumeSpace(available: { _ in free }, clones: { _ in clones })
  }

  func testEveryItemTakesAtLeastABlockAndSumsSaturate() {
    XCTAssertEqual(SpaceNeed(bytes: 10, items: 3).onDisk, 10 + 3 * 4_096)
    XCTAssertEqual(SpaceNeed(bytes: .max, items: 1).onDisk, .max)
    XCTAssertEqual(SpaceNeed(bytes: 1, items: .max).onDisk, .max)
    XCTAssertEqual((SpaceNeed(bytes: .max, items: 1) + SpaceNeed(bytes: 1, items: 1)).bytes, .max)
  }

  func testAShortfallSaysWhatIsNeededAndWhatThereIs() throws {
    let need = SpaceNeed(bytes: 100_000, items: 1)
    let short = try XCTUnwrap(
      SpaceCheck.shortfall(of: need, onVolumeOf: sandbox.root, space: space(free: 50_000)))
    XCTAssertEqual(short.needed, need.onDisk)
    XCTAssertEqual(short.available, 50_000)
    XCTAssertNil(
      SpaceCheck.shortfall(of: need, onVolumeOf: sandbox.root, space: space(free: need.onDisk)),
      "exactly enough fits")
  }

  /// A server or a share that does not say how much room it has is not
  /// refused: the write reports a full disk itself.
  func testAVolumeThatDoesNotSayIsNeverRefused() throws {
    let huge = SpaceNeed(bytes: 1 << 50, items: 1)
    XCTAssertNil(SpaceCheck.shortfall(of: huge, onVolumeOf: sandbox.root, space: space(free: nil)))
    let remote = try XCTUnwrap(URL(string: "s3://bucket/folder"))
    XCTAssertNil(SpaceCheck.shortfall(of: huge, onVolumeOf: remote, space: space(free: 0)))
  }

  /// One walk gives the progress count (a package is one item) and the bytes
  /// (a package's contents are written all the same).
  func testTheScannerMeasuresFoldersAndWhatPackagesHold() throws {
    let album = try sandbox.dir("Album")
    try sandbox.file("a.jpg", bytes: 1_000, in: album)
    let tool = try sandbox.dir("Tool.app", in: album)
    try sandbox.file("binary", bytes: 3_000, in: try sandbox.dir("Contents", in: tool))
    let plan = scanner.scan(kind: .copy, sources: [album], destination: try sandbox.dir("dest"))
    XCTAssertEqual(plan.totalItems, 3, "Album, a.jpg and the package as one")
    let need = try XCTUnwrap(plan.footprints[album.path])
    XCTAssertEqual(need.bytes, 4_000)
    XCTAssertEqual(need.items, 5, "Album, a.jpg, Tool.app, Contents, binary")
  }

  func testAMoveWithinAVolumeAndACloneWriteNothing() throws {
    let file = try sandbox.file("big.bin", bytes: 5_000)
    let dest = try sandbox.dir("dest")
    let move = scanner.scan(kind: .move, sources: [file], destination: dest)
    XCTAssertEqual(
      SpaceCheck.need(of: move, resolutions: [:], destinationClones: false), SpaceNeed())
    let copy = scanner.scan(kind: .copy, sources: [file], destination: dest)
    XCTAssertEqual(
      SpaceCheck.need(of: copy, resolutions: [:], destinationClones: true), SpaceNeed())
    XCTAssertEqual(
      SpaceCheck.need(of: copy, resolutions: [:], destinationClones: false),
      SpaceNeed(bytes: 5_000, items: 1))
  }

  func testASkippedConflictWritesNothing() throws {
    let dest = try sandbox.dir("dest")
    try sandbox.file("x.txt", bytes: 9, in: dest)
    let incoming = try sandbox.file("x.txt", bytes: 5_000, in: try sandbox.dir("a"))
    let plan = scanner.scan(kind: .copy, sources: [incoming], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    XCTAssertEqual(
      SpaceCheck.need(of: plan, resolutions: [conflict.id: .skip], destinationClones: false),
      SpaceNeed())
    XCTAssertEqual(
      SpaceCheck.need(of: plan, resolutions: [conflict.id: .replace], destinationClones: false),
      SpaceNeed(bytes: 5_000, items: 1))
  }
}
