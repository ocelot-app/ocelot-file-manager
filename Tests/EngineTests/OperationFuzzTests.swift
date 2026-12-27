import XCTest

/// Random copies and moves over small random trees: folders of one name
/// inside each other, links (also broken, also out of the tree), hard
/// links, packages, names that differ in case. After each run, and after
/// Undo, Redo and Undo again, nothing may be gone for good, nothing may be
/// in the Trash that no Replace was chosen for, and Undo must give back the
/// tree as it was.
///
/// Not part of `make test`: `make test-fuzz` runs it, each time from another
/// seed. A finding names its seed; `make test-fuzz FIRST=<seed> SEEDS=1`
/// repeats it.
final class OperationFuzzTests: XCTestCase {
  /// How many findings are printed in full; the rest are only counted.
  private static let shown = 5

  func testRandomTransfersLoseNothing() async throws {
    let environment = ProcessInfo.processInfo.environment
    let first = environment["FUZZ_FIRST"].flatMap { UInt64($0) } ?? 1
    let count = environment["FUZZ_SEEDS"].flatMap { UInt64($0) } ?? 200
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    var findings: [String] = []
    for seed in first..<(first + count) {
      var run = try FuzzCase(seed: seed, base: sandbox.root.appendingPathComponent("s\(seed)"))
      await run.execute()
      findings += run.findings
      try? FileManager.default.removeItem(at: run.base)
    }
    for finding in findings.prefix(Self.shown) { XCTFail(finding) }
    XCTAssertEqual(findings.count, 0, "seeds \(first)..<\(first + count)")
  }
}

/// SplitMix64: the same seed gives the same case on every machine.
private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// Path in the world → "d", "f:<text>" or "l:<target>"; links are not followed.
private typealias World = [String: String]

private struct FuzzCase {
  let seed: UInt64
  let base: URL
  let root: URL
  let outside: URL
  let trash: URL
  var findings: [String] = []
  private var random: SeededGenerator
  private var folders: [URL]
  private var items: [URL] = []
  private let fm = FileManager.default

  init(seed: UInt64, base: URL) throws {
    self.seed = seed
    self.base = base
    root = base.appendingPathComponent("root")
    outside = base.appendingPathComponent("outside")
    trash = base.appendingPathComponent("TRASH")
    random = SeededGenerator(state: seed)
    folders = [root]
    for folder in [root, outside, trash] {
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data("sentinel".utf8).write(to: outside.appendingPathComponent("keep.txt"))
    FileOperations.trashLocation = .folder(trash)
  }

  // MARK: The tree

  private static let names = [
    "A", "B", "B", "B", "C", "x.txt", "x.txt", "y", "b", "P.app", ".DS_Store",
  ]
  private static let maxDepth = 4

  private mutating func buildTree() {
    var token = 0
    for _ in 0..<Int.random(in: 6...16, using: &random) {
      guard let parent = folders.randomElement(using: &random),
        let name = Self.names.randomElement(using: &random)
      else { continue }
      let url = parent.appendingPathComponent(name)
      if FSIdentity.exists(url) { continue }
      let roll = name == ".DS_Store" ? 5 : Int.random(in: 0..<10, using: &random)
      switch roll {
      case 0..<4:
        guard parent.pathComponents.count - root.pathComponents.count < Self.maxDepth,
          (try? fm.createDirectory(at: url, withIntermediateDirectories: false)) != nil
        else { continue }
        folders.append(url)
      case 4..<7:
        token += 1
        guard (try? Data("t\(token)".utf8).write(to: url)) != nil else { continue }
      case 7..<9:
        let targets = folders + items + [outside, base.appendingPathComponent("missing")]
        guard let target = targets.randomElement(using: &random),
          (try? fm.createSymbolicLink(at: url, withDestinationURL: target)) != nil
        else { continue }
      default:
        let files = items.filter {
          (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        guard let original = files.randomElement(using: &random),
          (try? fm.linkItem(at: original, to: url)) != nil
        else { continue }
      }
      items.append(url)
    }
  }

  // MARK: Reading the world

  private func snapshot(_ folder: URL, prefix: String) -> World {
    var result: World = [:]
    guard let walk = fm.enumerator(atPath: folder.path) else { return result }
    for case let path as String in walk {
      let url = folder.appendingPathComponent(path)
      var status = stat()
      guard lstat(url.path, &status) == 0 else { continue }
      switch status.st_mode & S_IFMT {
      case S_IFDIR: result[prefix + path] = "d"
      case S_IFLNK:
        result[prefix + path] =
          "l:" + ((try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? "?")
      default:
        result[prefix + path] = "f:" + ((try? String(contentsOf: url, encoding: .utf8)) ?? "?")
      }
    }
    return result
  }

  private func world() -> World {
    snapshot(root, prefix: "R/")
      .merging(snapshot(outside, prefix: "O/")) { first, _ in first }
      .merging(snapshot(trash, prefix: "T/")) { first, _ in first }
  }

  private static func isLive(_ path: String) -> Bool { !path.hasPrefix("T/") }

  /// How many files and links hold each value; folders are not counted.
  private static func counts(_ world: World, liveOnly: Bool = false) -> [String: Int] {
    var counts: [String: Int] = [:]
    for (path, value) in world where value != "d" && (!liveOnly || isLive(path)) {
      counts[value, default: 0] += 1
    }
    return counts
  }

  private static func text(_ world: World) -> String {
    world.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
  }

  private func name(_ url: URL) -> String {
    if url.path == root.path { return "." }
    guard url.path.hasPrefix(root.path + "/") else { return url.path }
    return String(url.path.dropFirst(root.path.count + 1))
  }

  /// The world's path of a URL as it really lies: links in its parent resolved.
  private func key(_ url: URL) -> String? {
    let real = url.deletingLastPathComponent().resolvingSymlinksInPath()
      .appendingPathComponent(url.lastPathComponent).path
    for (folder, prefix) in [(root, "R/"), (outside, "O/"), (trash, "T/")] {
      let path = folder.resolvingSymlinksInPath().path
      if real.hasPrefix(path + "/") { return prefix + String(real.dropFirst(path.count + 1)) }
    }
    return nil
  }

  /// The values at `key` and below it; names compare as the volume compares them.
  private static func values(under key: String, in world: World) -> [String] {
    let lower = key.lowercased()
    return world.filter { entry in
      let path = entry.key.lowercased()
      return entry.value != "d" && (path == lower || path.hasPrefix(lower + "/"))
    }.map(\.value)
  }

  // MARK: The transfer

  private mutating func pickTransfer() -> (sources: [URL], destination: URL) {
    var sources: [URL] = []
    for _ in 0..<Int.random(in: 1...3, using: &random) {
      if let item = items.randomElement(using: &random) { sources.append(item) }
    }
    let reachableFolders = items.filter {
      var isFolder: ObjCBool = false
      return fm.fileExists(atPath: $0.path, isDirectory: &isFolder) && isFolder.boolValue
    }
    var destination = (folders + reachableFolders).randomElement(using: &random) ?? root
    // Now and then through a link to a folder: the same item by another path.
    let links = reachableFolders.filter {
      (try? fm.destinationOfSymbolicLink(atPath: $0.path)) != nil
    }
    guard Int.random(in: 0..<4, using: &random) == 0,
      let link = links.randomElement(using: &random),
      let child = ((try? fm.contentsOfDirectory(atPath: link.path)) ?? [])
        .randomElement(using: &random)
    else { return (sources, destination) }
    let through = link.appendingPathComponent(child)
    if Bool.random(using: &random) {
      sources[0] = through
    } else {
      var isFolder: ObjCBool = false
      if fm.fileExists(atPath: through.path, isDirectory: &isFolder), isFolder.boolValue {
        destination = through
      }
    }
    return (sources, destination)
  }

  /// The same plan as if source and destination were on different volumes.
  private static func onAnotherVolume(_ plan: OperationPlan) -> OperationPlan {
    OperationPlan(
      kind: plan.kind, destination: plan.destination,
      steps: plan.steps.map {
        TransferStep(
          source: $0.source, destination: $0.destination, isDirectory: $0.isDirectory,
          sameVolume: false, autoKeepBoth: $0.autoKeepBoth,
          sourceFingerprint: $0.sourceFingerprint)
      },
      conflicts: plan.conflicts.map {
        Conflict(
          source: $0.source, destination: $0.destination,
          incomingIsDirectory: $0.incomingIsDirectory,
          existingIsDirectory: $0.existingIsDirectory,
          sameVolume: false, existingSize: $0.existingSize,
          existingModified: $0.existingModified,
          incomingSize: $0.incomingSize, incomingModified: $0.incomingModified,
          existingHoldsSource: $0.existingHoldsSource,
          existingFingerprint: $0.existingFingerprint,
          sourceFingerprint: $0.sourceFingerprint)
      }, rejected: plan.rejected, totalItems: plan.totalItems)
  }

  private mutating func report(_ kind: String, _ what: String, _ detail: String) {
    findings.append("[\(kind)] seed \(seed): \(what)\n\(detail)")
  }

  mutating func execute() async {
    buildTree()
    guard !items.isEmpty else { return }
    let before = world()
    let kind: OperationKind = Bool.random(using: &random) ? .move : .copy
    let (sources, destination) = pickTransfer()
    var plan = ConflictScanner().scan(kind: kind, sources: sources, destination: destination)
    if Int.random(in: 0..<4, using: &random) == 0 { plan = Self.onAnotherVolume(plan) }

    // What the user chose to transfer may leave its place; what a chosen
    // Replace names may go to the Trash. Nothing else may.
    let rejected = Set(plan.rejected.map(\.source.path))
    var mayLeave = Set<String>()
    for source in FSIdentity.outermost(sources) where !rejected.contains(source.path) {
      if let key = key(source) { mayLeave.formUnion(Self.values(under: key, in: before)) }
    }
    var resolutions: [Conflict.ID: Resolution] = [:]
    var choices: [String] = []
    let policy = [Resolution.skip, .replace, .keepBoth].randomElement(using: &random) ?? .skip
    for conflict in plan.conflicts {
      var allowed: [Resolution] = [.skip, .replace, .keepBoth]
      if conflict.bothDirectories { allowed += [.merge, .merge] }
      if conflict.existingHoldsSource { allowed.removeAll { $0 == .replace } }
      let choice = allowed.randomElement(using: &random) ?? .skip
      resolutions[conflict.id] = choice
      choices.append("\(name(conflict.source))=\(choice)")
      let replaces = choice == .replace || (choice == .merge && policy == .replace)
      if replaces, let key = key(conflict.destination) {
        mayLeave.formUnion(Self.values(under: key, in: before))
      }
    }
    let header =
      "  \(kind) \(sources.map(name)) -> \(name(destination)) | \(choices) merge=\(policy)"
      + "\n  before: \(Self.text(before))"

    let record: CompletedRecord
    do {
      record = try await OperationEngine().execute(
        plan: plan, resolutions: resolutions, mergePolicy: policy
      ) { _ in }
    } catch {
      report("THROW", "\(error)", header)
      return
    }
    let after = world()
    let detail = header + "\n  after:  \(Self.text(after))"
    let emptied = record.emptiedSources
    let remembered = systemFiles(of: emptied, in: before)
    checkNothingLost(
      from: before, to: after, mayLeave: mayLeave, emptied: emptied.count,
      remembered: remembered, detail: detail)
    guard let undo = record.undoOperation else { return }
    let clean = record.failures.isEmpty && !record.cancelled
    checkUndo(
      undo, restores: before, exactly: clean, remembered: remembered, detail: detail)
  }

  // MARK: The invariants

  /// How often each value was a system file of a folder the merge emptied:
  /// it went with its folder, and only Undo knows it until then.
  private func systemFiles(of emptied: [EmptiedFolder], in before: World) -> [String: Int] {
    var counts: [String: Int] = [:]
    for folder in emptied {
      guard let key = key(folder.url), let value = before[key + "/.DS_Store"] else { continue }
      counts[value, default: 0] += 1
    }
    return counts
  }

  /// `emptied` folders are gone on purpose, with their `remembered` system
  /// files; not one more of either.
  private mutating func checkNothingLost(
    from before: World, to after: World, mayLeave: Set<String>, emptied: Int,
    remembered: [String: Int], detail: String
  ) {
    let had = Self.counts(before)
    let has = Self.counts(after)
    for (value, count) in had
    where has[value, default: 0] < count - remembered[value, default: 0] {
      report("DESTROYED", "\(value): \(count) -> \(has[value, default: 0])", detail)
    }
    let foldersBefore = before.values.filter { $0 == "d" }.count
    let foldersAfter = after.values.filter { $0 == "d" }.count
    if foldersAfter < foldersBefore - emptied {
      report("FOLDER DESTROYED", "\(foldersBefore) -> \(foldersAfter)", detail)
    }
    let live = Self.counts(after, liveOnly: true)
    for (value, count) in Self.counts(before, liveOnly: true)
    where live[value, default: 0] < count && !mayLeave.contains(value) {
      report("TRASHED UNASKED", "\(value): \(count) -> \(live[value, default: 0])", detail)
    }
  }

  /// Undo, Redo, Undo. A step may refuse (an item changed its place through
  /// a link that was itself moved); it must never lose anything, and after
  /// a clean run a step that succeeds gives back the tree exactly.
  private mutating func checkUndo(
    _ operation: FileOp, restores before: World, exactly: Bool, remembered: [String: Int],
    detail: String
  ) {
    var stack = UndoStack()
    stack.push(operation)
    let operations = FileOperations()
    let had = Self.counts(before)
    let expected = before.filter { Self.isLive($0.key) }
    let steps: [(String, Bool)] = [("UNDO", true), ("REDO", false), ("UNDO 2", true)]
    for (step, isUndo) in steps {
      let done: Bool
      do {
        if isUndo { try stack.undo(using: operations) } else { try stack.redo(using: operations) }
        done = true
      } catch {
        done = false
      }
      let now = world()
      let has = Self.counts(now)
      let state = detail + "\n  now:    \(Self.text(now))"
      for (value, count) in had
      where has[value, default: 0] < count - (isUndo ? 0 : remembered[value, default: 0]) {
        report("\(step) DESTROYED", "\(value): \(count) -> \(has[value, default: 0])", state)
      }
      guard done else { return }
      if isUndo, exactly, now.filter({ Self.isLive($0.key) }) != expected {
        report("\(step) DIFFERS", "the tree is not as it was", state)
        return
      }
    }
  }
}
