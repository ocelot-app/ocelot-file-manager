import XCTest

/// Packages on their way to another volume, copied with their bytes counted:
/// whole or not at all, never into an item that took the target's name.
final class FileCopierPackageTests: XCTestCase {
  var sandbox: Sandbox!
  let dataCopier = FileCopier(clones: false, reportInterval: .zero)
  let bigSize = 3 * 1_024 * 1_024

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Foo.app/Contents: a 3 MB file, a small one, a link to the big one and a
  /// private folder; an xattr and an old date on the package itself.
  private func makePackage() throws -> URL {
    let package = try sandbox.dir("Foo.app")
    let contents = try sandbox.dir("Contents", in: package)
    try sandbox.file("a.bin", bytes: bigSize, in: contents)
    try sandbox.file("small.txt", bytes: 4, in: contents)
    try FileManager.default.createSymbolicLink(
      atPath: contents.appendingPathComponent("link").path, withDestinationPath: "a.bin")
    let sub = try sandbox.dir("sub", in: contents)
    try sandbox.file("b.bin", bytes: 10, in: sub)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sub.path)
    XCTAssertEqual(setxattr(package.path, "com.example.tag", "hello", 5, 0, 0), 0)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_577_836_800)], ofItemAtPath: package.path)
    return package
  }

  private func leftovers(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
      $0.hasSuffix(".partial")
    }
  }

  func testAPackageArrivesWholeWithLinksAttributesAndDates() throws {
    let package = try makePackage()
    let dest = try sandbox.dir("dest")
    let target = dest.appendingPathComponent("Foo.app")
    let reports = PackageReports()
    try dataCopier.copyPackage(package, to: target) { reports.add($0, $1) }

    let contents = target.appendingPathComponent("Contents")
    XCTAssertEqual(
      try Data(contentsOf: contents.appendingPathComponent("a.bin")),
      try Data(contentsOf: package.appendingPathComponent("Contents/a.bin")))
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: contents.appendingPathComponent("link").path), "a.bin")
    let subMode =
      try FileManager.default.attributesOfItem(
        atPath: contents.appendingPathComponent("sub").path)[.posixPermissions] as? Int
    XCTAssertEqual(subMode, 0o700)
    XCTAssertEqual(
      getxattr(target.path, "com.example.tag", nil, 0, 0, 0), 5, "the xattr came along")
    let date = try FileManager.default.attributesOfItem(atPath: target.path)[.modificationDate]
    XCTAssertEqual((date as? Date)?.timeIntervalSince1970, 1_577_836_800)
    XCTAssertEqual(try leftovers(in: dest), [], "the staging name is gone")

    let expected = Int64(bigSize + 4 + 10)
    XCTAssertEqual(reports.totals, Set([expected]), "the total counts files, not the link")
    XCTAssertEqual(reports.copied, reports.copied.sorted(), "bytes only grow")
    XCTAssertEqual(reports.copied.last, expected, "the small files count too")
  }

  /// Recursive copyfile would create the folder read-only and then fail to
  /// fill it: such a package goes through FileManager, whole.
  func testAPackageWithAReadOnlyFolderStillCopies() throws {
    let package = try makePackage()
    let sealed = package.appendingPathComponent("Contents/sub")
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealed.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed.path)
    }
    XCTAssertTrue(try FileCopier.survey(package).needsPlainCopy)
    let target = try sandbox.dir("dest").appendingPathComponent("Foo.app")
    try dataCopier.copyPackage(package, to: target) { _, _ in }
    let copied = target.appendingPathComponent("Contents/sub")
    XCTAssertTrue(FSIdentity.exists(copied.appendingPathComponent("b.bin")))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copied.path)
  }

  /// A drop box cannot be read: the tree is not staged there, it is copied whole.
  func testAPackageIntoADropBoxIsCopiedWholeWithoutStaging() throws {
    let package = try makePackage()
    let dropBox = try sandbox.dir("Drop Box")
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: dropBox.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dropBox.path) }
    let target = dropBox.appendingPathComponent("Foo.app")
    let reports = PackageReports()
    try dataCopier.copyPackage(package, to: target) { reports.add($0, $1) }
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dropBox.path)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: dropBox.path), ["Foo.app"])
    XCTAssertTrue(FSIdentity.exists(target.appendingPathComponent("Contents/a.bin")))
    XCTAssertEqual(reports.copied, [], "a whole copy by FileManager moves no bar")
  }

  func testALockedItemInsideMakesThePackageCopyPlain() throws {
    let package = try makePackage()
    let locked = package.appendingPathComponent("Contents/small.txt")
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
    XCTAssertTrue(
      try FileCopier.survey(package).needsPlainCopy, "a locked copy could not be cleaned up")
  }

  func testAnUnreadableFileInsideFailsTheWholeCopyAndNamesIt() throws {
    let package = try makePackage()
    let locked = package.appendingPathComponent("Contents/sub/b.bin")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
    }
    let dest = try sandbox.dir("dest")
    let target = dest.appendingPathComponent("Foo.app")

    XCTAssertThrowsError(try dataCopier.copyPackage(package, to: target) { _, _ in }) { error in
      let path = (error as NSError).userInfo[NSFilePathErrorKey] as? String
      XCTAssertEqual(path.map { URL(fileURLWithPath: $0).lastPathComponent }, "b.bin")
    }
    XCTAssertFalse(FSIdentity.exists(target), "a package missing a file is no copy at all")
    XCTAssertEqual(try leftovers(in: dest), [])
  }

  func testCancelInsideAPackageLeavesNothing() async throws {
    let package = try makePackage()
    let dest = try sandbox.dir("dest")
    let target = dest.appendingPathComponent("Foo.app")
    let copier = dataCopier
    let task = Task {
      _ = try copier.copyPackage(package, to: target) { _, _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      try await task.value
      XCTFail("the copy ran to the end")
    } catch is CancellationError {
      XCTAssertFalse(FSIdentity.exists(target))
      XCTAssertEqual(try leftovers(in: dest), [])
    }
  }

  func testATargetThatAppearedMeanwhileIsLeftAlone() throws {
    let package = try makePackage()
    let dest = try sandbox.dir("dest")
    let theirs = try sandbox.dir("Foo.app", in: dest)
    try sandbox.file("their.txt", bytes: 2, in: theirs)

    XCTAssertThrowsError(
      try dataCopier.copyPackage(package, to: theirs) { _, _ in }
    ) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
    }
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: theirs.path), ["their.txt"],
      "nothing was copied into the other item")
    XCTAssertEqual(try leftovers(in: dest), [])
  }

  func testTheTotalNeverFollowsALinkOutOfThePackage() throws {
    let outside = try sandbox.file("outside.bin", bytes: 1_000)
    let package = try sandbox.dir("Bar.app")
    try FileManager.default.createSymbolicLink(
      at: package.appendingPathComponent("out"), withDestinationURL: outside)
    try sandbox.file("in.txt", bytes: 7, in: package)
    XCTAssertEqual(try FileCopier.survey(package), FileCopier.PackageSurvey(bytes: 7))
  }
}

/// (copied, total) pairs gathered from the copying thread.
private final class PackageReports: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`: written from the copying thread, read by the test.
  private var pairs: [(Int64, Int64)] = []

  func add(_ copied: Int64, _ total: Int64) {
    lock.lock()
    defer { lock.unlock() }
    pairs.append((copied, total))
  }

  var copied: [Int64] {
    lock.lock()
    defer { lock.unlock() }
    return pairs.map { copied, _ in copied }
  }

  var totals: Set<Int64> {
    lock.lock()
    defer { lock.unlock() }
    return Set(pairs.map { _, total in total })
  }
}
