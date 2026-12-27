import XCTest

/// Random trees in every format that has a writer, with random entries
/// replaced by random content: after each update every other file must
/// read back byte for byte, and every other entry must be listed as before.
///
/// A small fixed set of seeds runs with the other tests. For more:
/// `TEST_RUNNER_FUZZ_FIRST=<seed> TEST_RUNNER_FUZZ_SEEDS=<count>` before
/// the `xcodebuild … -only-testing:OcelotTests/ArchiveUpdateFuzzTests`
/// call. A finding names its seed.
final class ArchiveUpdateFuzzTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// How an archive of each kind is made from a tree.
  private enum Kind: CaseIterable {
    case zip, zipStored, zipWithDescriptors, zipByDitto
    case tarUstar, tarPax, tarGnu, tarGzip, tarXz, tarBzip2
    case tarGzipJoined, tarXzJoined

    /// With an extension: `zip` adds its own to a name that has none.
    var name: String { "archive-\(self).packed" }

    func make(of tree: URL, in sandbox: Sandbox) throws -> URL {
      switch self {
      case .zip: return try sandbox.zipArchive(name, of: tree)
      case .zipStored: return try sandbox.zipArchive(name, of: tree, options: ["-0"])
      case .zipWithDescriptors: return try sandbox.zipArchive(name, of: tree, options: ["-fd"])
      case .zipByDitto:
        let archive = sandbox.root.appendingPathComponent(name)
        try runTool("/usr/bin/ditto", ["-c", "-k", "--norsrc", tree.path, archive.path])
        return archive
      case .tarUstar: return try tar(tree, sandbox, ["--format=ustar"])
      case .tarPax: return try tar(tree, sandbox, ["--format=pax"])
      case .tarGnu: return try tar(tree, sandbox, ["--format=gnutar"])
      case .tarGzip: return try tar(tree, sandbox, ["-z"])
      case .tarXz: return try tar(tree, sandbox, ["-J"])
      case .tarBzip2: return try tar(tree, sandbox, ["-j"])
      case .tarGzipJoined: return try joined(tree, sandbox, ["-z"])
      case .tarXzJoined: return try joined(tree, sandbox, ["-J"])
      }
    }

    /// The tar cut in two in the middle of an entry, each part compressed
    /// by itself: such a file is one archive.
    private func joined(_ tree: URL, _ sandbox: Sandbox, _ options: [String]) throws -> URL {
      let plain = try Data(contentsOf: try tar(tree, sandbox, ["--format=pax"]))
      let archive = sandbox.root.appendingPathComponent(name)
      var file = Data()
      for (number, part) in [plain.prefix(777), plain.dropFirst(777)].enumerated() {
        let raw = sandbox.root.appendingPathComponent("part-\(number)")
        try part.write(to: raw)
        let packed = sandbox.root.appendingPathComponent("packed-\(number)")
        try runTool(
          "/usr/bin/tar",
          ["-c", "--format=raw"] + options + ["-f", packed.path, raw.lastPathComponent],
          cwd: sandbox.root)
        file += try Data(contentsOf: packed)
      }
      try file.write(to: archive)
      return archive
    }

    private func tar(_ tree: URL, _ sandbox: Sandbox, _ options: [String]) throws -> URL {
      try sandbox.tarArchive(name, of: tree, options: options)
    }
  }

  /// Characters that mean something to a shell, a glob, a substitution or
  /// an archive header, and letters outside ASCII.
  private static let nameParts = [
    "a", "B", "7", "file", "data", " ", ".", "-", "_", "é", "ж", "日本", "[1]", "*", "?", "~",
    "|", "#", ",", ";", "@", "%", "!", "&", "'", "(x)", "+", "=", "{y}",
  ]

  private func randomName(_ generator: inout FixtureGenerator, index: Int) -> String {
    var name = "n\(index)"  // distinct on a volume that ignores case, and never "." or ".."
    for _ in 0..<Int.random(in: 1...5, using: &generator) {
      name += Self.nameParts[Int.random(in: 0..<Self.nameParts.count, using: &generator)]
    }
    // A name long enough to need a tar extension, now and then.
    if Int.random(in: 0..<8, using: &generator) == 0 {
      name += String(repeating: "long", count: 30)
    }
    return name + [".txt", ".bin", "", ".tar.gz"][Int.random(in: 0..<4, using: &generator)]
  }

  private func randomContent(_ generator: inout FixtureGenerator) -> Data {
    let size = [0, 1, 511, 512, 513, 4_096, 40_000][Int.random(in: 0..<7, using: &generator)]
    if Bool.random(using: &generator) {
      return .random(size, seed: UInt64.random(in: 0...UInt64.max, using: &generator))
    }
    return Data(repeating: UInt8.random(in: 32...126, using: &generator), count: size)
  }

  private func randomTree(_ generator: inout FixtureGenerator) -> [String: Data] {
    var files: [String: Data] = [:]
    var folders = [""]
    for index in 0..<Int.random(in: 2...10, using: &generator) {
      let folder = folders[Int.random(in: 0..<folders.count, using: &generator)]
      let name = randomName(&generator, index: index)
      switch Int.random(in: 0..<6, using: &generator) {
      case 0 where folders.count < 5: folders.append(folder + name + "/")
      case 1: files[folder + name + "/"] = Data()  // an empty folder
      default: files[folder + name] = randomContent(&generator)
      }
    }
    files["n-first.txt"] = .text("always one file")
    return files
  }

  func testRandomUpdatesKeepEveryOtherEntry() throws {
    let environment = ProcessInfo.processInfo.environment
    let first = environment["FUZZ_FIRST"].flatMap { UInt64($0) } ?? 1
    let count = environment["FUZZ_SEEDS"].flatMap { UInt64($0) } ?? 24
    for seed in first..<(first + count) {
      try runCase(seed: seed)
      sandbox.tearDown()
      sandbox = try Sandbox()
    }
  }

  private func runCase(seed: UInt64) throws {
    var generator = FixtureGenerator(seed: seed)
    // Every kind comes up in any 12 seeds in a row.
    let kind = Kind.allCases[Int(seed % UInt64(Kind.allCases.count))]
    let files = randomTree(&generator)
    let archive = try kind.make(of: try sandbox.tree(files), in: sandbox)
    // A writer leaves out a name its format cannot hold (ustar: a last
    // part longer than 100 bytes), so only what the archive holds is updated.
    let index = try ArchiveProbe.index(of: archive)
    let paths = files.keys.sorted().filter { !$0.hasSuffix("/") && index.entry(at: $0) != nil }
    guard !paths.isEmpty else { return XCTFail("seed \(seed), \(kind): no file in the archive") }
    for _ in 0..<Int.random(in: 1...3, using: &generator) {
      let path = paths[Int.random(in: 0..<paths.count, using: &generator)]
      do {
        try XCTContext.runActivity(named: "seed \(seed), \(kind), “\(path)”") { _ in
          _ = try sandbox.assertUpdates(archive, path, with: randomContent(&generator))
        }
      } catch {
        XCTFail("seed \(seed), \(kind), “\(path)”: \(error)")
        return
      }
    }
  }
}
