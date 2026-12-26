import XCTest

/// The system tool that reads 7z, rar and other formats also reads a text
/// manifest as an archive, whatever the file is named.
final class ArchiveManifestTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// A text manifest can name files of this Mac as the contents of its
  /// entries, and the system tool reads it as an archive. None of those
  /// bytes may come out of it.
  func testAManifestThatNamesALocalFileGivesNoneOfItsBytes() throws {
    let secret = try sandbox.file("secret.txt")
    try Data("TOP-SECRET".utf8).write(to: secret)
    for name in ["m.cpio", "m.7z", "m.rar", "m.iso", "m.tar.bz2", "m.tar", "m.zip"] {
      let archive = sandbox.root.appendingPathComponent(name)
      try Data("#mtree\n./leak type=file contents=\(secret.path)\n".utf8).write(to: archive)
      let out = try sandbox.dir("out-\(name)")
      let single = out.appendingPathComponent("single")
      guard let opened = try? ArchiveIndexCache(capacity: 1).open(archive) else { continue }
      let cache = sandbox.root.appendingPathComponent("cache-\(name)")
      XCTAssertThrowsError(
        try ArchiveMaterializer(root: cache).extractAll(from: opened, into: out, password: nil),
        name)
      for entry in opened.index.entries where !entry.isDirectory {
        XCTAssertThrowsError(
          try opened.reader.extract(entry, to: single, password: nil, progress: { _ in }), name)
      }
      XCTAssertEqual(treeSnapshot(out), [], name)
    }
  }
}
