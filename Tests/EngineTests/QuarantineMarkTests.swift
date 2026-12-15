import XCTest

/// The mark a server download gets: what Gatekeeper needs, and nothing of
/// the address that is not for a file's attributes.
final class QuarantineMarkTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  func testADownloadsMarkNamesTheServerWithoutCredentials() throws {
    let origin = try XCTUnwrap(
      URL(string: "davs://me:secret@cloud.example.com/dav/a%20b.dmg?token=1#x"))
    let mark = QuarantineMark.download(from: origin)
    XCTAssertEqual(mark["LSQuarantineType"] as? String, "LSQuarantineTypeOtherDownload")
    XCTAssertEqual(mark["LSQuarantineAgentName"] as? String, AppIdentity.fullName)
    let data = try XCTUnwrap(mark["LSQuarantineDataURL"] as? URL)
    XCTAssertEqual(data.absoluteString, "davs://cloud.example.com/dav/a%20b.dmg")
  }

  func testATreeIsMarkedToTheBottomAndTheMarkReadsBack() throws {
    let top = try sandbox.dir("download")
    let inner = try sandbox.dir("App.app", in: top)
    let file = try sandbox.file("tool", bytes: 4, in: inner)
    let origin = try XCTUnwrap(URL(string: "s3://bucket/download/"))
    try QuarantineMark.put(QuarantineMark.download(from: origin), onTree: top)
    for item in [top, inner, file] {
      let mark = try XCTUnwrap(QuarantineMark.properties(of: item), item.lastPathComponent)
      XCTAssertEqual(mark["LSQuarantineAgentName"] as? String, AppIdentity.fullName)
    }
  }
}
