import XCTest

/// Formats that can be read but are not written: the archive stays as it is.
final class ArchiveFormatRefusalTests: XCTestCase {
  private var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testFormatsWithoutAWriterAreRefused() throws {
    let tree = try sandbox.tree(["a.txt": .text("x"), "é.txt": .text("y")])
    let forms = [
      ("7zip", "packed.7z", "7-Zip"), ("odc", "portable.cpio", "CPIO"),
      ("newc", "new.cpio", "CPIO"), ("iso9660", "disc.iso", "ISO"), ("xar", "table.xar", "XAR"),
    ]
    for (format, name, shown) in forms {
      let archive = try sandbox.tarArchive(name, of: tree, options: ["--format=\(format)"])
      try sandbox.assertRefuses(archive, "a.txt", .formatNotWritable(shown))
    }
  }

  /// A rar file is refused by its first bytes, before anything reads it.
  func testARarIsRefusedBeforeItIsRead() throws {
    let archive = sandbox.root.appendingPathComponent("photos.rar")
    try (Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]) + Data(count: 64)).write(
      to: archive)
    try sandbox.assertRefuses(
      archive, "a.txt", .formatNotWritable("RAR"),
      mark: ArchiveEntryMark(size: 1, modified: nil, crc32: nil))
  }
}
