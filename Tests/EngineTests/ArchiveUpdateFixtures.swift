import Foundation
import XCTest

/// Fixtures and readers shared by the archive update tests.
extension Sandbox {
  /// Files (path → content) under a new folder; a path ending in "/" is an empty folder.
  @discardableResult
  func tree(_ files: [String: Data], named name: String = "src") throws -> URL {
    let folder = try dir(name)
    for (path, data) in files {
      let url = folder.appendingPathComponent(path)
      if path.hasSuffix("/") {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        continue
      }
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
    }
    return folder
  }

  /// `/usr/bin/zip` over the whole tree, with any extra options.
  func zipArchive(_ name: String, of tree: URL, options: [String] = []) throws -> URL {
    let archive = root.appendingPathComponent(name)
    try runTool("/usr/bin/zip", ["-q", "-r"] + options + [archive.path, "."], cwd: tree)
    return archive
  }

  /// `/usr/bin/tar` over the whole tree in the given format.
  func tarArchive(_ name: String, of tree: URL, options: [String]) throws -> URL {
    let archive = root.appendingPathComponent(name)
    try runTool("/usr/bin/tar", ["-c"] + options + ["-f", archive.path, "."], cwd: tree)
    return archive
  }

  func changedFile(_ data: Data, named name: String = "changed.bin") throws -> URL {
    let url = root.appendingPathComponent(name)
    try data.write(to: url)
    return url
  }
}

enum ArchiveProbe {
  static func index(of archive: URL) throws -> ArchiveIndex {
    ArchiveIndex(rawEntries: try ArchiveReaders.open(archive).reader.readEntries())
  }

  static func entry(_ path: String, in archive: URL) throws -> ArchiveEntry {
    try XCTUnwrap(try index(of: archive).entry(at: path), "no entry \(path)")
  }

  /// Every extractable file's bytes, by path, read through Ocelot's own readers.
  static func contents(of archive: URL, scratch: URL) throws -> [String: Data] {
    let reader = try ArchiveReaders.open(archive).reader
    let index = ArchiveIndex(rawEntries: try reader.readEntries())
    let folder = scratch.appendingPathComponent("probe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var contents: [String: Data] = [:]
    for (number, entry) in index.entries.enumerated()
    where !entry.isDirectory && entry.isExtractable {
      let target = folder.appendingPathComponent("\(number)")
      try reader.extract(entry, to: target, password: nil, progress: { _ in })
      contents[entry.path] = try Data(contentsOf: target)
    }
    return contents
  }

  /// What the listing says of every entry but its place in the file.
  static func listing(of archive: URL) throws -> [String] {
    try index(of: archive).entries.map { entry in
      let date = entry.modified.map { String($0.timeIntervalSince1970) } ?? "-"
      return "\(entry.path)|\(entry.isDirectory)|\(entry.size)|\(date)|\(entry.isExecutable)"
    }
  }
}

extension Data {
  static func random(_ count: Int, seed: UInt64) -> Data {
    var generator = FixtureGenerator(seed: seed)
    return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
  }

  static func text(_ string: String) -> Data { Data(string.utf8) }
}

/// SplitMix64: the same bytes for the same seed on every run.
struct FixtureGenerator: RandomNumberGenerator {
  private var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

extension Sandbox {
  /// Names in the archive's folder that an update must not leave behind.
  func leftovers(beside archive: URL) -> [String] {
    let names =
      (try? FileManager.default.contentsOfDirectory(
        atPath: archive.deletingLastPathComponent().path)) ?? []
    return names.filter { StagingLedger.isStagingName($0) }
  }

  /// Updates `path` in `archive` in place through `ArchiveUpdater` and
  /// checks what Ocelot's readers then find: the new content under `path`,
  /// every other file's bytes and every other entry's listing as before.
  @discardableResult
  func assertUpdates(
    _ archive: URL, _ path: String, with content: Data, updater: ArchiveUpdater = ArchiveUpdater(),
    saved: Date? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws -> ArchiveEntryMark {
    let before = try ArchiveProbe.contents(of: archive, scratch: root)
    let listingBefore = try ArchiveProbe.listing(of: archive)
    let changed = try changedFile(content, named: "changed-\(UUID().uuidString)")
    if let saved {
      try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: changed.path)
    }
    defer { try? FileManager.default.removeItem(at: changed) }
    let entry = try ArchiveProbe.entry(path, in: archive)
    let mark = try updater.update(
      .init(archive: archive, entryPath: path, expected: ArchiveEntryMark(entry), file: changed))

    var expected = before
    expected[path] = content
    let after = try ArchiveProbe.contents(of: archive, scratch: root)
    XCTAssertEqual(after.keys.sorted(), expected.keys.sorted(), file: file, line: line)
    for (name, data) in expected {
      XCTAssertEqual(after[name], data, "content of \(name)", file: file, line: line)
    }
    let listingAfter = try ArchiveProbe.listing(of: archive)
    // Sorted: a format written again in full puts the replaced entry last.
    XCTAssertEqual(
      listingAfter.filter { !$0.hasPrefix(path + "|") }.sorted(),
      listingBefore.filter { !$0.hasPrefix(path + "|") }.sorted(), file: file, line: line)
    XCTAssertEqual(
      mark, ArchiveEntryMark(try ArchiveProbe.entry(path, in: archive)), file: file, line: line)
    XCTAssertEqual(leftovers(beside: archive), [], file: file, line: line)
    return mark
  }

  /// Runs an update that must be refused, and checks that the archive is
  /// byte for byte what it was and nothing was left beside it.
  func assertRefuses(
    _ archive: URL, _ path: String, _ expected: ArchiveUpdateError,
    mark: ArchiveEntryMark? = nil, updater: ArchiveUpdater = ArchiveUpdater(),
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let bytesBefore = try? Data(contentsOf: archive)
    let changed = try changedFile(.text("changed"), named: "changed-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: changed) }
    let known = try mark ?? ArchiveEntryMark(try ArchiveProbe.entry(path, in: archive))
    XCTAssertThrowsError(
      try updater.update(
        .init(archive: archive, entryPath: path, expected: known, file: changed)),
      file: file, line: line
    ) { error in
      XCTAssertEqual(error as? ArchiveUpdateError, expected, file: file, line: line)
    }
    XCTAssertEqual(try? Data(contentsOf: archive), bytesBefore, file: file, line: line)
    XCTAssertEqual(leftovers(beside: archive), [], file: file, line: line)
  }
}
