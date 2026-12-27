import XCTest

/// An archive larger than 4 GB: offsets that only ZIP64 fields hold are
/// real here, not reached by a lowered limit. Writes about 13 GB into the
/// temporary folder and removes it.
final class ArchiveUpdateLoadTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  private static let bigSize: UInt64 = (1 << 32) + (64 << 20)

  func testOffsetsPastFourGigabytes() throws {
    let tree = try sandbox.tree([
      "a-first.txt": .text("before the big one\n"), "z-last.txt": .text("after the big one\n"),
    ])
    let big = tree.appendingPathComponent("big.bin")
    FileManager.default.createFile(atPath: big.path, contents: nil)
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: Self.bigSize)
    // Something that is not zeros at both ends.
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data.random(4_096, seed: 1))
    try handle.seek(toOffset: Self.bigSize - 4_096)
    try handle.write(contentsOf: Data.random(4_096, seed: 2))
    try handle.close()
    // Stored, in this order: the last entry's record begins past 4 GB.
    let archive = sandbox.root.appendingPathComponent("big.zip")
    try runTool(
      "/usr/bin/zip", ["-q", "-0", archive.path, "a-first.txt", "big.bin", "z-last.txt"], cwd: tree)
    try FileManager.default.removeItem(at: big)
    XCTAssertGreaterThan(try offset(of: "z-last.txt", in: archive), 1 << 32)

    // The entry past 4 GB is replaced: its new offset needs the wide field again.
    try update(archive, "z-last.txt", with: .text("changed, past four gigabytes\n"))
    XCTAssertGreaterThan(try offset(of: "z-last.txt", in: archive), 1 << 32)
    // The first entry grows: every later record moves, the big one included.
    try update(archive, "a-first.txt", with: .random(100_000, seed: 3))
    XCTAssertEqual(try ArchiveProbe.entry("big.bin", in: archive).size, Int64(Self.bigSize))
    // The system's tool reads the directory the same way.
    let listed = try runTool("/usr/bin/zipinfo", ["-1", archive.path])
    XCTAssertEqual(
      listed.split(separator: "\n").map(String.init).sorted(),
      ["a-first.txt", "big.bin", "z-last.txt"])
  }

  private func offset(of path: String, in archive: URL) throws -> UInt64 {
    guard case .zip(let offset, _, _, _, _, _) = try ArchiveProbe.entry(path, in: archive).locator
    else { throw XCTSkip("not a zip entry") }
    return offset
  }

  /// Through `ArchiveUpdater`, whose own check compares every other record
  /// byte for byte; here only the small entries are read back.
  private func update(_ archive: URL, _ path: String, with content: Data) throws {
    let changed = try sandbox.changedFile(content)
    let entry = try ArchiveProbe.entry(path, in: archive)
    let mark = try ArchiveUpdater().update(
      .init(archive: archive, entryPath: path, expected: ArchiveEntryMark(entry), file: changed))
    let updated = try ArchiveProbe.entry(path, in: archive)
    XCTAssertEqual(mark, ArchiveEntryMark(updated))
    let out = sandbox.root.appendingPathComponent("read-back")
    defer { try? FileManager.default.removeItem(at: out) }
    try ArchiveReaders.open(archive).reader.extract(
      updated, to: out, password: nil, progress: { _ in })
    XCTAssertEqual(try Data(contentsOf: out), content)
    XCTAssertEqual(sandbox.leftovers(beside: archive), [])
  }
}
