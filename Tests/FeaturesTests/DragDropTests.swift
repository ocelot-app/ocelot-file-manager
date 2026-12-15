import AppKit
import XCTest

/// The private drag payload is trusted only when it carries this process's
/// nonce: any app can write the type, so the type alone must not make a drop
/// a move of whatever paths it names.
@MainActor
final class DragDropTests: XCTestCase {
  func testOnlyThisProcessesPayloadIsInternal() throws {
    let file = URL(fileURLWithPath: "/tmp/a.txt")
    let entry = ArchiveURL.url(
      archiveFile: URL(fileURLWithPath: "/tmp/x.zip"), innerPath: "inner/b.txt")
    let own = try XCTUnwrap(DragDrop.encodeInternal([file, entry]))
    XCTAssertEqual(DragDrop.decodeInternal(own), [file, entry], "archive entries round-trip too")

    let forged = try JSONEncoder().encode(
      DragDrop.InternalPayload(nonce: "another process", urls: ["/Users/me/.ssh"]))
    XCTAssertNil(DragDrop.decodeInternal(forged), "a foreign payload names nothing")
    XCTAssertNil(
      DragDrop.decodeInternal(Data("[\"/Users/me/.ssh\"]".utf8)),
      "the old plain-path form is not accepted either")
  }

  func testOnlyFileAndArchiveURLsSurviveDecoding() {
    let decoded = DragDrop.decode([
      "https://evil.example/Users", "ftp://host/x", "file:///tmp/ok.txt", "archive:///tmp/x.zip!/a",
      "not a url", "",
    ])
    XCTAssertEqual(decoded.map(\.scheme), ["file", "archive"])
  }

  func testAForeignProviderOfThePrivateTypeIsNotAnInternalDrop() async throws {
    let forged = try JSONEncoder().encode(
      DragDrop.InternalPayload(nonce: "elsewhere", urls: ["/Users/me/Documents"]))
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: DragDrop.pathsType.identifier, visibility: .all
    ) { completion in
      completion(forged, nil)
      return nil
    }
    let dropped = await DragDrop.extract(from: [provider])
    XCTAssertFalse(dropped.isInternal)
    XCTAssertTrue(dropped.urls.isEmpty, "nothing from the forged payload reaches the drop")

    let genuine = DragDrop.provider(for: [URL(fileURLWithPath: "/tmp/mine.txt")]) { $0 }
    let ours = await DragDrop.extract(from: [genuine])
    XCTAssertTrue(ours.isInternal)
    XCTAssertEqual(ours.urls, [URL(fileURLWithPath: "/tmp/mine.txt")])
  }
}
