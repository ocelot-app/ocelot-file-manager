import XCTest

/// The core's view of server URLs, and what the core refuses
/// without a remote operations delegate.
final class RemoteURLTests: XCTestCase {
  func testRemoteIsNeitherFileNorArchive() throws {
    XCTAssertTrue(RemoteURL.isRemote(try XCTUnwrap(URL(string: "davs://host/a/"))))
    XCTAssertTrue(RemoteURL.isRemote(try XCTUnwrap(URL(string: "s3://slug/"))))
    XCTAssertFalse(RemoteURL.isRemote(URL(fileURLWithPath: "/tmp")))
    XCTAssertFalse(RemoteURL.isRemote(ArchiveURL.root(of: URL(fileURLWithPath: "/tmp/a.zip"))))
  }

  func testRootParentAndSegments() throws {
    let deep = try XCTUnwrap(URL(string: "davs://host:8443/a/b%20c/"))
    XCTAssertEqual(RemoteURL.root(of: deep).absoluteString, "davs://host:8443/")
    XCTAssertEqual(RemoteURL.host(of: deep), "host")
    XCTAssertEqual(RemoteURL.parent(of: deep)?.absoluteString, "davs://host:8443/a/")
    XCTAssertEqual(
      RemoteURL.parent(of: try XCTUnwrap(URL(string: "davs://host:8443/a/")))?.absoluteString,
      "davs://host:8443/")
    XCTAssertNil(RemoteURL.parent(of: try XCTUnwrap(URL(string: "davs://host:8443/"))))
    XCTAssertNil(RemoteURL.parent(of: try XCTUnwrap(URL(string: "davs://host:8443"))))
    XCTAssertTrue(RemoteURL.isRoot(try XCTUnwrap(URL(string: "s3://slug"))))
    let segments = RemoteURL.segments(of: deep)
    XCTAssertEqual(segments.map(\.title), ["host", "a", "b c"])
    XCTAssertEqual(
      segments.map(\.url.absoluteString),
      ["davs://host:8443/", "davs://host:8443/a/", "davs://host:8443/a/b%20c/"])
    XCTAssertEqual(StandardLocations.parent(of: deep)?.absoluteString, "davs://host:8443/a/")
  }

  func testWithoutADelegateRemoteRenamesAndMovesAreRefused() throws {
    let operations = FileOperations()
    let remote = try XCTUnwrap(URL(string: "davs://host/a.txt"))
    XCTAssertThrowsError(try operations.rename(remote, to: "b.txt")) { error in
      XCTAssertEqual(
        error as? FileSystemError,
        .unsupported(String(localized: "This cannot be undone on a server.")))
    }
    XCTAssertThrowsError(try operations.moveItem(remote, into: URL(fileURLWithPath: "/tmp")))
    let sandbox = try Sandbox()
    defer { sandbox.tearDown() }
    let local = try sandbox.file("x.txt")
    XCTAssertEqual(
      try operations.rename(local, to: "y.txt").lastPathComponent, "y.txt",
      "local renames are untouched")
  }
}
