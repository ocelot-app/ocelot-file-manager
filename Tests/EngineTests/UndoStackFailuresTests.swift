import XCTest

/// A step whose undo failed for a passing reason (its disk unplugged, its
/// server silent) stays to be tried again; one refused for good is dropped.
final class UndoStackFailuresTests: XCTestCase {
  var sandbox: Sandbox!
  var stack = UndoStack()
  let ops = FileOperations()

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    stack = UndoStack()
  }
  override func tearDown() { sandbox.tearDown() }

  /// A path on a disk that is not mounted: no /Volumes entry has this name.
  private func onAbsentDisk(_ name: String) -> URL {
    URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/\(name)")
  }

  private func fingerprint(_ url: URL) throws -> FSIdentity.Fingerprint {
    try XCTUnwrap(FSIdentity.Fingerprint.of(url))
  }

  func testAMoveBackFromAnUnpluggedDiskStaysToBeUndone() throws {
    let target = try sandbox.dir("target")
    let here = try ops.move([try sandbox.file("b.txt", bytes: 1)], into: target)
    let away = MoveRecord(
      from: sandbox.root.appendingPathComponent("a.txt"), to: onAbsentDisk("a.txt"),
      fingerprint: try fingerprint(target))
    let op = FileOp.move([away] + here)
    stack.push(op)

    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(_, _, _, let reason)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertTrue(reason.contains("not connected"), reason)
    }
    XCTAssertTrue(sandbox.exists(sandbox.root.appendingPathComponent("b.txt")), "b came back")
    XCTAssertEqual(stack.undoOps, [.move([away])], "the unplugged one waits for its disk")
    XCTAssertEqual(stack.redoOps.count, 1)

    XCTAssertThrowsError(try stack.undo(using: ops))
    XCTAssertEqual(stack.undoOps, [.move([away])], "still there on the next press")
  }

  /// The item is here, the disk it came from is unplugged: the message says
  /// so, nothing is copied, and the step waits for the disk.
  func testAMoveBackToAnUnpluggedDiskSaysSoAndWaits() throws {
    let here = try sandbox.file("report.bin", bytes: 8)
    let record = MoveRecord(
      from: onAbsentDisk("report.bin"), to: here, fingerprint: try fingerprint(here))
    stack.push(.move([record]))
    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(_, _, _, let reason)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertTrue(reason.contains("goes back to is not connected"), reason)
    }
    XCTAssertEqual(stack.undoOps, [.move([record])])
    XCTAssertEqual(try names(), ["report.bin"], "untouched, nothing copied beside it")
  }

  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
  }

  func testARenameOnAnUnpluggedDiskStaysToBeUndone() throws {
    let file = try sandbox.file("a.txt", bytes: 1)
    let op = FileOp.rename(
      from: onAbsentDisk("a.txt"), to: onAbsentDisk("b.txt"), fingerprint: try fingerprint(file))
    stack.push(op)
    XCTAssertThrowsError(try stack.undo(using: ops))
    XCTAssertEqual(stack.undoOps, [op])
    XCTAssertEqual(stack.redoOps, [])
  }

  /// The same item gone from a disk that is there: dropped, as before.
  func testAnItemGoneFromAMountedDiskIsDropped() throws {
    let created = try sandbox.file("copy.txt", bytes: 1)
    let record = CreatedRecord.of(created)
    try FileManager.default.removeItem(at: created)
    stack.push(.copy(created: [record]))
    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(_, let remaining, _, let reason)? = error as? UndoError else {
        return XCTFail("\(error)")
      }
      XCTAssertNil(remaining)
      XCTAssertTrue(reason.contains("no longer exists"), reason)
    }
    XCTAssertEqual(stack.undoOps, [])
  }

  func testOnlyAMissingVolumeCountsAsAway() throws {
    XCTAssertTrue(UndoStack.isAway(onAbsentDisk("x")))
    XCTAssertFalse(UndoStack.isAway(sandbox.root.appendingPathComponent("x")))
    XCTAssertFalse(UndoStack.isAway(try XCTUnwrap(URL(string: "https://example.com/Volumes/x"))))
    // The startup disk's entry in /Volumes is a link to "/", never away.
    let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
    let link = entries.first { name in
      let path = "/Volumes/\(name)"
      return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == "/"
    }
    if let link {
      XCTAssertFalse(UndoStack.isAway(URL(fileURLWithPath: "/Volumes/\(link)/no-such-item")))
    }
  }

  func testOnlyNetworkAndDeviceErrorsMayPass() {
    let timedOut = NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))
    let wrapped = NSError(
      domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
      userInfo: [NSUnderlyingErrorKey: timedOut])
    XCTAssertTrue(UndoStack.isPassing(wrapped))
    XCTAssertTrue(UndoStack.isPassing(FileSystemError.timedOut(path: "/x")))
    XCTAssertTrue(UndoStack.isPassing(URLError(.cannotConnectToHost)))
    XCTAssertFalse(UndoStack.isPassing(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
    XCTAssertFalse(UndoStack.isPassing(CocoaError(.fileNoSuchFile)))
    XCTAssertFalse(UndoStack.isPassing(URLError(.badServerResponse)))
  }
}
