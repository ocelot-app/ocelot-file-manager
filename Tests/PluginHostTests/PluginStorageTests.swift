import XCTest

/// A plugin's `storage.json`: strings only, every dimension capped, damaged
/// files start empty, writes persist across instances.
final class PluginStorageTests: XCTestCase {
  var sandbox: PluginSandbox!
  override func setUpWithError() throws { sandbox = try PluginSandbox() }
  override func tearDown() { sandbox.tearDown() }

  private var folder: URL {
    sandbox.root.appendingPathComponent("PluginData/dev.test", isDirectory: true)
  }

  func testValuesPersistAcrossInstancesAndKeysAreSorted() throws {
    let store = PluginStorage(dataFolder: folder)
    try store.set("b", "2")
    try store.set("a", "1")
    XCTAssertEqual(store.get("a"), "1")
    let again = PluginStorage(dataFolder: folder)
    XCTAssertEqual(again.get("b"), "2", "read back from storage.json")
    XCTAssertEqual(again.keys(), ["a", "b"])
    try again.remove("a")
    XCTAssertNil(PluginStorage(dataFolder: folder).get("a"))
    try again.remove("missing")  // removing nothing is not an error
  }

  func testKeysAreAGrammarAndValuesAreCapped() throws {
    let store = PluginStorage(dataFolder: folder)
    for bad in [
      "", String(repeating: "k", count: PluginStorage.maxKeyLength + 1), "tab\there", "nul\u{0}",
    ] {
      XCTAssertThrowsError(try store.set(bad, "v"), bad) {
        XCTAssertEqual($0 as? PluginStorage.Failure, .invalidKey)
      }
      XCTAssertNil(store.get(bad))
    }
    XCTAssertNoThrow(try store.set(String(repeating: "k", count: PluginStorage.maxKeyLength), "v"))
    XCTAssertThrowsError(
      try store.set("big", String(repeating: "x", count: PluginStorage.maxValueBytes + 1))
    ) {
      XCTAssertEqual($0 as? PluginStorage.Failure, .valueTooLarge)
    }
    XCTAssertNoThrow(
      try store.set("ok", String(repeating: "x", count: PluginStorage.maxValueBytes)))
  }

  func testTheStoreIsBoundedInKeysAndBytes() throws {
    let store = PluginStorage(dataFolder: folder)
    for index in 0..<PluginStorage.maxKeys { try store.set("k\(index)", "v") }
    XCTAssertThrowsError(try store.set("one-too-many", "v")) {
      XCTAssertEqual($0 as? PluginStorage.Failure, .full)
    }
    XCTAssertNoThrow(try store.set("k0", "replaced"), "an existing key may change")
    let chunk = String(repeating: "y", count: PluginStorage.maxValueBytes)
    var filled = 0
    for index in 0..<40 {
      do {
        try store.set("k\(index)", chunk)
        filled += 1
      } catch PluginStorage.Failure.full { break }
    }
    XCTAssertLessThan(filled, 40, "the file size cap stops the store before 40 × 64 KB")
    let size = try XCTUnwrap(store.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    XCTAssertLessThanOrEqual(size, PluginStorage.maxFileBytes)
    XCTAssertEqual(store.get("k39"), "v", "a refused write changes nothing")
  }

  func testADamagedFileStartsEmptyAndIsReported() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: folder.appendingPathComponent(PluginStorage.fileName))
    let store = PluginStorage(dataFolder: folder)
    var reported: [String] = []
    store.onDamagedFile = { reported.append($0) }
    XCTAssertNil(store.get("a"))
    XCTAssertEqual(store.keys(), [])
    XCTAssertEqual(reported.count, 1, "reported once, not per read")
    try store.set("a", "1")
    XCTAssertEqual(PluginStorage(dataFolder: folder).get("a"), "1", "replaced by a good file")
  }
}
