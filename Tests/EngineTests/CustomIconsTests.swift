import XCTest

/// Custom icons are snapshotted and restored from extended attributes alone;
/// no AppKit here, so the icon data is synthesized.
final class CustomIconsTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// What NSWorkspace leaves behind for a file: a resource fork and the flag.
  private func fakeIcon(_ bytes: String, on url: URL) throws {
    try CustomIcons.setXattr(CustomIcons.resourceForkName, Data(bytes.utf8), on: url.path)
    try CustomIcons.restore(
      CustomIconState(
        hasCustomIcon: true,
        resourceFork: Data(bytes.utf8), iconFile: nil), to: url)
  }

  func testAFileRoundTripsThroughSnapshotAndRestore() throws {
    let file = try sandbox.file("notes.txt", bytes: 3)
    XCTAssertEqual(try CustomIcons.snapshot(file), .none)
    try fakeIcon("icon A", on: file)
    XCTAssertTrue(CustomIcons.hasCustomIcon(file))
    let withIcon = try CustomIcons.snapshot(file)
    XCTAssertEqual(withIcon.resourceFork, Data("icon A".utf8))
    try CustomIcons.restore(.none, to: file)
    XCTAssertFalse(CustomIcons.hasCustomIcon(file))
    XCTAssertEqual(
      try CustomIcons.snapshot(file), .none, "nothing left behind, not even zeroed Finder info")
    try CustomIcons.restore(withIcon, to: file)
    XCTAssertEqual(try CustomIcons.snapshot(file), withIcon)
    XCTAssertEqual(try Data(contentsOf: file).count, 3, "the file's own data is never touched")
  }

  func testAFolderIconFileComesAndGoesWithTheState() throws {
    let folder = try sandbox.dir("Projects")
    let iconFile = folder.appendingPathComponent(CustomIcons.folderIconFileName)
    let state = CustomIconState(
      hasCustomIcon: true, resourceFork: nil,
      iconFile: .init(resourceFork: Data("icns".utf8), finderInfo: nil))
    try CustomIcons.restore(state, to: folder)
    XCTAssertTrue(FileManager.default.fileExists(atPath: iconFile.path))
    XCTAssertTrue(CustomIcons.hasCustomIcon(folder))
    XCTAssertEqual(try CustomIcons.snapshot(folder), state)
    try CustomIcons.restore(.none, to: folder)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: iconFile.path), "the hidden icon file is removed")
    XCTAssertFalse(CustomIcons.hasCustomIcon(folder))
  }

  func testOtherFinderFlagsSurviveTheIconFlag() throws {
    let file = try sandbox.file("a.txt")
    var info = Data(count: 32)
    info[8] = 0x40  // kIsInvisible, an unrelated flag
    try CustomIcons.setXattr(CustomIcons.finderInfoName, info, on: file.path)
    try CustomIcons.restore(
      CustomIconState(hasCustomIcon: true, resourceFork: nil, iconFile: nil), to: file)
    try CustomIcons.restore(.none, to: file)
    let after = try XCTUnwrap(try CustomIcons.xattr(CustomIcons.finderInfoName, of: file.path))
    XCTAssertEqual(after[8], 0x40, "only the custom-icon bit changes")
  }

  func testUndoAndRedoPutTheIconsBack() throws {
    let file = try sandbox.file("a.txt")
    try fakeIcon("old icon", on: file)
    let before = try CustomIcons.snapshot(file)
    try fakeIcon("new icon", on: file)  // what a change did
    var stack = UndoStack()
    stack.push(.customIcon(title: "Change Icon", url: file, state: before))
    try stack.undo(using: FileOperations())
    XCTAssertEqual(try CustomIcons.snapshot(file).resourceFork, Data("old icon".utf8))
    try stack.redo(using: FileOperations())
    XCTAssertEqual(try CustomIcons.snapshot(file).resourceFork, Data("new icon".utf8))
    XCTAssertEqual(stack.undoTitle, "Change Icon")
  }

  func testAnOversizedForkIsAnErrorNeverAbsent() throws {
    let file = try sandbox.file("big.bin")
    try CustomIcons.setXattr(
      CustomIcons.resourceForkName, Data(count: CustomIcons.maxIconBytes + 1), on: file.path)
    XCTAssertThrowsError(try CustomIcons.snapshot(file)) { error in
      XCTAssertEqual(error as? CustomIconError, .tooLarge(file))
    }
  }

  func testARestoreIntoAReadOnlyFolderFailsLoudly() throws {
    let folder = try sandbox.dir("Locked")
    XCTAssertEqual(chmod(folder.path, 0o555), 0)
    defer { chmod(folder.path, 0o755) }
    guard getuid() != 0 else { throw XCTSkip("root writes anywhere") }
    let state = CustomIconState(
      hasCustomIcon: true, resourceFork: nil,
      iconFile: .init(resourceFork: Data("x".utf8), finderInfo: nil))
    XCTAssertThrowsError(try CustomIcons.restore(state, to: folder))
  }
}
