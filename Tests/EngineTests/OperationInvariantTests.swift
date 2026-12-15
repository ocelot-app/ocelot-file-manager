import XCTest

/// Property test of the data-safety invariant over random small trees:
/// random sources and destination among the nodes, random resolutions.
/// After the run every file that existed is still somewhere accounted for
/// (its place, a recorded move, a recorded Trash record); after Undo the
/// tree is exactly what it was. A failure prints the seed to replay it.
final class OperationInvariantTests: XCTestCase {
  var sandbox: Sandbox!
  let scanner = ConflictScanner()
  let engine = OperationEngine()
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// SplitMix64: the same seed builds the same tree and makes the same choices.
  struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
  }

  /// Names chosen so that clashes, nesting and case-only twins happen often.
  static let folderNames = ["a", "b", "B", "c"]
  static let fileNames = ["a", "d.txt", "e.txt", ".hidden"]

  /// Relative path → contents (nil for a folder): the exact state of the tree.
  private func snapshot(_ root: URL) throws -> [String: Data?] {
    var result: [String: Data?] = [:]
    let prefix = root.standardizedFileURL.path + "/"
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    else { return result }
    for case let url as URL in walker {
      let relative = String(url.standardizedFileURL.path.dropFirst(prefix.count))
      let isDir = (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory ?? false
      result[relative] = isDir ? .some(nil) : .some(try Data(contentsOf: url))
    }
    return result
  }

  private func grow(_ folder: URL, depth: Int, random: inout Random) throws {
    for name in Self.fileNames where random.chance(55) {
      try sandbox.file(name, bytes: 1 + random.below(3), in: folder)
    }
    guard depth > 0 else { return }
    for name in Self.folderNames where random.chance(50) {
      let child = folder.appendingPathComponent(name, isDirectory: true)
      // A case-only twin of an existing folder is skipped on a case-insensitive volume.
      guard !FileManager.default.fileExists(atPath: child.path) else { continue }
      try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
      try grow(child, depth: depth - 1, random: &random)
    }
  }

  private func nodes(_ root: URL) throws -> (folders: [URL], all: [URL]) {
    var folders = [root]
    var all: [URL] = []
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    else { return (folders, all) }
    for case let url as URL in walker {
      all.append(url.standardizedFileURL)
      if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory ?? false {
        folders.append(url.standardizedFileURL)
      }
    }
    return (folders, all)
  }

  /// A failed seed runs again, alone, with
  /// `TEST_RUNNER_OCELOT_TEST_SEED=<seed> make test` (xcodebuild hands the
  /// test process the variable without the prefix).
  func testRandomOperationsKeepEveryFileAndUndoExactly() async throws {
    if let replay = ProcessInfo.processInfo.environment["OCELOT_TEST_SEED"].flatMap(UInt64.init) {
      return try await runCase(seed: replay)
    }
    let base = UInt64(Date().timeIntervalSince1970) & 0xFFFF
    for iteration in 0..<120 {
      let seed = base &* 1_000 &+ UInt64(iteration)
      try await runCase(seed: seed)
    }
  }

  private func runCase(seed: UInt64) async throws {
    let caseInsensitive = try sandbox.isCaseInsensitive()
    var random = Random(state: seed)
    let tree = try sandbox.dir("tree-\(seed)")
    try grow(tree, depth: 3, random: &random)
    let (folders, all) = try nodes(tree)
    guard !all.isEmpty else { return }
    let before = try snapshot(tree)

    let kind: OperationKind = random.chance(50) ? .move : .copy
    var sources: [URL] = []
    for _ in 0..<(1 + random.below(3)) { sources.append(random.pick(all)) }
    let destination = random.pick(folders)
    let plan = scanner.scan(kind: kind, sources: sources, destination: destination)
    var resolutions: [Conflict.ID: Resolution] = [:]
    for conflict in plan.conflicts {
      resolutions[conflict.id] = random.pick(ConflictWalkthroughChoices.choices(for: conflict))
    }
    let mergePolicy = random.pick([Resolution.skip, .replace, .keepBoth])
    let context =
      "seed \(seed): \(kind) \(sources.map(\.lastPathComponent)) → \(destination.lastPathComponent) \(resolutions.values.map(\.rawValue)) inner \(mergePolicy.rawValue)"

    let record = try await engine.execute(
      plan: plan, resolutions: resolutions, mergePolicy: mergePolicy
    ) { _ in }

    // 1. Nothing disappears: every file is at its place, where a move or a
    //    Trash record says it went, and with the same bytes.
    for (relative, contents) in before {
      guard let contents else { continue }
      let original = tree.appendingPathComponent(relative)
      let candidates =
        [original]
        + Self.relocations(of: original, record: record, caseInsensitive: caseInsensitive)
      let survived = candidates.contains { (try? Data(contentsOf: $0)) == contents }
      XCTAssertTrue(survived, "\(context): \(relative) is gone")
    }

    // 2. Undo is exact.
    if let op = record.undoOperation {
      var stack = UndoStack()
      stack.push(op)
      do {
        try stack.undo(using: ops)
      } catch {
        XCTFail("\(context): undo failed: \(error)")
        return
      }
    }
    XCTAssertEqual(try snapshot(tree), before, "\(context): the tree after Undo")
    try FileManager.default.removeItem(at: tree)
  }

  /// Where `url` may be now, according to the record: under a moved folder's
  /// new place or inside a trashed item's Trash location. On a
  /// case-insensitive volume a record may spell a folder `b` that the tree
  /// spells `B` (a merge into a case twin): the same folder.
  private static func relocations(of url: URL, record: CompletedRecord, caseInsensitive: Bool)
    -> [URL]
  {
    func folded(_ path: String) -> String { caseInsensitive ? path.lowercased() : path }
    let pairs =
      record.moved.map { ($0.from.path, $0.to.path) }
      + (record.trashed + record.trashedSources).map { ($0.original.path, $0.trashed.path) }
    // An item may move twice in one operation (merged in, then moved on by a
    // later source): follow the records until nothing new turns up.
    var places: [String] = [url.standardizedFileURL.path]
    var index = 0
    while index < places.count, places.count < maxRelocations {
      let path = places[index]
      for (from, to) in pairs where FSIdentity.path(folded(path), isInside: folded(from)) {
        let next = to + path.dropFirst(from.count)
        if !places.contains(next) { places.append(next) }
      }
      index += 1
    }
    return places.dropFirst().map { URL(fileURLWithPath: $0) }
  }

  /// More hops than any random case takes; a cycle in the records stops here.
  private static let maxRelocations = 64

  /// Every record names the path the caller gave, never the volume's
  /// canonical form of it: panes reload by the paths they show.
  func testRecordsNameThePathsTheCallerGave() async throws {
    let src = try sandbox.dir("src")
    let album = try sandbox.dir("Album", in: src)
    try sandbox.file("a.txt", bytes: 1, in: album)
    try sandbox.file("b.txt", bytes: 1, in: try sandbox.dir("inner", in: album))
    let dest = try sandbox.dir("dest")
    try sandbox.dir("Album", in: dest)
    let plan = scanner.scan(kind: .move, sources: [album], destination: dest)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await engine.execute(
      plan: plan, resolutions: [conflict.id: .merge], mergePolicy: .skip
    ) { _ in }
    let prefix = sandbox.root.standardizedFileURL.path
    for url in record.moved.flatMap({ [$0.from, $0.to] }) + record.trashedSources.map(\.original) {
      XCTAssertTrue(url.path.hasPrefix(prefix), "\(url.path) is not under \(prefix)")
    }
  }
}

/// The sheet's choices, mirrored here so the Engine tests need no app layer:
/// Merge for two folders, no Replace when the item there holds the source.
enum ConflictWalkthroughChoices {
  static func choices(for conflict: Conflict) -> [Resolution] {
    var all: [Resolution] = [.skip, .replace, .keepBoth]
    if conflict.bothDirectories { all.append(.merge) }
    return conflict.existingHoldsSource ? all.filter { $0 != .replace } : all
  }
}
