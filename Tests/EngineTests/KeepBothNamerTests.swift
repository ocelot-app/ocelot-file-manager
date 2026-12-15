import XCTest

final class KeepBothNamerTests: XCTestCase {
  let dir = URL(fileURLWithPath: "/dest", isDirectory: true)

  private func namer(existing: Set<String>) -> (URL) -> Bool {
    { existing.contains($0.lastPathComponent) }
  }

  func testFreeNameIsKept() {
    let src = URL(fileURLWithPath: "/src/report.pdf")
    let out = KeepBothNamer.uniqueURL(
      for: src, in: dir, isDirectory: false, existsCheck: namer(existing: []))
    XCTAssertEqual(out.lastPathComponent, "report.pdf")
  }

  func testSequenceSkipsExistingNumbers() {
    let src = URL(fileURLWithPath: "/src/report.pdf")
    let out = KeepBothNamer.uniqueURL(
      for: src, in: dir, isDirectory: false,
      existsCheck: namer(existing: ["report.pdf", "report 2.pdf"]))
    XCTAssertEqual(out.lastPathComponent, "report 3.pdf")
  }

  func testFoldersAndDotfilesKeepWholeName() {
    let folder = URL(fileURLWithPath: "/src/Photos.2024", isDirectory: true)
    let out = KeepBothNamer.uniqueURL(
      for: folder, in: dir, isDirectory: true,
      existsCheck: namer(existing: ["Photos.2024"]))
    XCTAssertEqual(out.lastPathComponent, "Photos.2024 2")

    let dotfile = URL(fileURLWithPath: "/src/.zshrc")
    let out2 = KeepBothNamer.uniqueURL(
      for: dotfile, in: dir, isDirectory: false,
      existsCheck: namer(existing: [".zshrc"]))
    XCTAssertEqual(out2.lastPathComponent, ".zshrc 2")
  }

  func testMultiPartExtensionSplitsOnLastDot() {
    let src = URL(fileURLWithPath: "/src/archive.tar.gz")
    let out = KeepBothNamer.uniqueURL(
      for: src, in: dir, isDirectory: false,
      existsCheck: namer(existing: ["archive.tar.gz"]))
    XCTAssertEqual(out.lastPathComponent, "archive.tar 2.gz")
  }

  // MARK: Names at the limit

  func testANameAtTheLimitIsShortenedToFit() {
    let name = String(repeating: "a", count: 251) + ".txt"  // 255 bytes
    let out = KeepBothNamer.uniqueURL(
      for: URL(fileURLWithPath: "/src/" + name), in: dir, isDirectory: false,
      existsCheck: namer(existing: [name]))
    XCTAssertEqual(out.lastPathComponent.utf8.count, KeepBothNamer.maxNameBytes)
    XCTAssertTrue(out.lastPathComponent.hasSuffix(" 2.txt"), "the number and extension stay")
  }

  /// Multi-byte letters are dropped whole: the name stays valid UTF-8.
  func testAMultiByteNameIsShortenedByWholeCharacters() {
    let name = String(repeating: "ж", count: 127)  // 254 bytes, a folder
    let out = KeepBothNamer.uniqueURL(
      for: URL(fileURLWithPath: "/src/" + name), in: dir, isDirectory: true,
      existsCheck: namer(existing: [name]))
    let result = out.lastPathComponent
    XCTAssertLessThanOrEqual(result.utf8.count, KeepBothNamer.maxNameBytes)
    XCTAssertTrue(result.hasSuffix(" 2"))
    XCTAssertTrue(result.dropLast(2).allSatisfy { $0 == "ж" })
  }

  /// On a real volume: a copy of a 255-byte file into its own folder lands.
  func testACopyOfAFileWithALongNameIntoItsFolderSucceeds() throws {
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    let source = try sandbox.file(String(repeating: "é", count: 125) + ".txt", bytes: 3)
    let copies = try FileOperations().copy([source], into: sandbox.root)
    XCTAssertEqual(copies.count, 1)
    XCTAssertTrue(sandbox.exists(copies[0]))
    XCTAssertNotEqual(copies[0].lastPathComponent, source.lastPathComponent)
  }
}
