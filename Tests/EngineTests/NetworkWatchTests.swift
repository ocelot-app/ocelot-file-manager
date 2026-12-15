import XCTest

/// The file-system type of a network mount, and what it means for watching.
final class NetworkWatchTests: XCTestCase {
  func testTheMountCarriesItsFileSystemType() {
    let table = MountTable(networkMounts: [
      MountTable.Mount(path: "/Volumes/share", fileSystemType: "SMBFS"),
      MountTable.Mount(path: "/Volumes/share/nfs", fileSystemType: "nfs"),
    ])
    XCTAssertEqual(
      table.networkMount(for: URL(fileURLWithPath: "/Volumes/share/a"))?.fileSystemType, "smbfs",
      "lowercased")
    XCTAssertEqual(
      table.networkMount(for: URL(fileURLWithPath: "/Volumes/share/nfs/b"))?.fileSystemType, "nfs",
      "the deepest mount wins")
    XCTAssertNil(table.networkMount(for: URL(fileURLWithPath: "/Users/me")))
    XCTAssertEqual(table.networkMountPoints, ["/Volumes/share/nfs", "/Volumes/share"])
  }

  func testThePolicyTable() {
    let smb = NetworkWatchPolicy.for(fileSystemType: "smbfs")
    XCTAssertTrue(smb.usesNotifications)
    XCTAssertEqual(smb.fullListingAfter, NetworkWatchPolicy.smbFullListingAfter)
    for other in ["nfs", "webdav", "afpfs", "", nil] as [String?] {
      let policy = NetworkWatchPolicy.for(fileSystemType: other)
      XCTAssertFalse(policy.usesNotifications, "\(other ?? "nil") has no server notifications")
      XCTAssertEqual(policy.fullListingAfter, NetworkWatchPolicy.pollFullListingAfter)
    }
    XCTAssertTrue(NetworkWatchPolicy.for(fileSystemType: "SMBFS").usesNotifications)
  }

  func testTheIntervalFollowsFocusEventsAndCost() {
    let timing = NetworkCheckTiming.standard
    XCTAssertEqual(
      timing.interval(focused: true, watching: false, cheapStamp: true), .seconds(1),
      "the folder looked at")
    XCTAssertEqual(timing.interval(focused: false, watching: false, cheapStamp: true), .seconds(4))
    XCTAssertEqual(
      timing.interval(focused: true, watching: false, cheapStamp: false), .seconds(4),
      "without a cheap stamp every check is a listing: not sped up")
    XCTAssertEqual(
      timing.interval(focused: true, watching: true, cheapStamp: true), .seconds(30),
      "events arrive: the safety check")
  }

  func testAListingIsNeededOnlyWhenTheStampMovedOrAFullOneIsDue() {
    let policy = NetworkWatchPolicy(usesNotifications: false, fullListingAfter: .seconds(30))
    XCTAssertTrue(
      policy.needsListing(stamp: "a", previous: nil, sinceListing: .seconds(1)),
      "nothing to compare yet")
    XCTAssertTrue(policy.needsListing(stamp: "a", previous: "a", sinceListing: nil), "never listed")
    XCTAssertFalse(policy.needsListing(stamp: "a", previous: "a", sinceListing: .seconds(29)))
    XCTAssertTrue(
      policy.needsListing(stamp: "a", previous: "a", sinceListing: .seconds(30)),
      "a full listing is due")
    XCTAssertTrue(policy.needsListing(stamp: "b", previous: "a", sinceListing: .seconds(1)))
    XCTAssertTrue(
      policy.needsListing(stamp: nil, previous: "a", sinceListing: .seconds(1)),
      "no stamp: the listing tells")
  }

  /// The server answers only when the test lets it: no margin on the clock
  /// decides whether the caller waited for it.
  func testAHungOpenTimesOutAndTheLateDescriptorIsClosed() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    let folder = try sandbox.dir("watched")
    let late = try ObservedDescriptor()
    let serverAnswers = DispatchSemaphore(value: 0)
    let fd = await NetworkWatchOpener.open(folder.path, timeout: .milliseconds(100)) { _ in
      serverAnswers.wait()
      return late.descriptor
    }
    XCTAssertNil(fd, "the caller got its answer while the server was still silent")
    XCTAssertFalse(late.isClosed)
    serverAnswers.signal()
    let closed = await waitUntil { late.isClosed }
    XCTAssertTrue(closed, "the descriptor that came after the deadline was closed, not leaked")

    let quick = await NetworkWatchOpener.open(folder.path)
    let descriptor = try XCTUnwrap(quick)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    close(descriptor)
    let missing = await NetworkWatchOpener.open(sandbox.root.appendingPathComponent("missing").path)
    XCTAssertNil(missing)
  }

  func testTheFolderStampFollowsChangesInside() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    let folder = try sandbox.dir("f")
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: folder.path)
    let first = await NetworkWatchOpener.folderStamp(folder)
    XCTAssertEqual(first, "1000.0")
    try sandbox.file("new.txt", in: folder)
    let second = await NetworkWatchOpener.folderStamp(folder)
    XCTAssertNotEqual(second, first, "a new entry moves the folder's date")
    let gone = await NetworkWatchOpener.folderStamp(sandbox.root.appendingPathComponent("gone"))
    XCTAssertNil(gone)
  }
}
