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
    let own = try XCTUnwrap(
      DragDrop.encodeInternal([file, entry], allowing: DragDrop.ownOperations))
    XCTAssertEqual(DragDrop.decodeInternal(own), [file, entry], "archive entries round-trip too")

    let forged = try JSONEncoder().encode(
      DragDrop.InternalPayload(nonce: "another process", urls: ["/Users/me/.ssh"], operations: 1))
    XCTAssertNil(DragDrop.decodeInternal(forged), "a foreign payload names nothing")
    XCTAssertNil(
      DragDrop.decodeInternal(Data("[\"/Users/me/.ssh\"]".utf8)),
      "the old plain-path form is not accepted either")
  }

  func testOnlyFilesArchiveEntriesAndServerItemsSurviveDecoding() {
    let decoded = DragDrop.decode([
      "https://evil.example/Users", "ftp://host/x", "file:///tmp/ok.txt", "archive:///tmp/x.zip!/a",
      "not a url", "", "davs://host/a.txt", "dav://host/a.txt", "s3://bucket/a.txt",
      "sftp://host/a.txt", "place:airdrop",
    ])
    XCTAssertEqual(decoded.map(\.scheme), ["file", "archive", "davs", "dav", "s3"])
  }

  func testAForeignProviderOfThePrivateTypeIsNotAnInternalDrop() async throws {
    let forged = try JSONEncoder().encode(
      DragDrop.InternalPayload(nonce: "elsewhere", urls: ["/Users/me/Documents"], operations: 1))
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

  /// SwiftUI's drop targets register for `public.data`: a type the app does not
  /// declare as data never reaches them, and it is all an archive entry carries.
  func testTheInternalDragTypeIsDeclaredAsData() throws {
    let plist = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Resources/Info.plist")
    let info = try XCTUnwrap(
      PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
        as? [String: Any])
    let types = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
    let paths = try XCTUnwrap(
      types.first { $0["UTTypeIdentifier"] as? String == DragDrop.pathsType.identifier })
    XCTAssertEqual(paths["UTTypeConformsTo"] as? [String], ["public.data"])
  }

  func testATextFileOutOfAnArchiveIsReadAsAFileNotAsATab() async {
    let zip = URL(fileURLWithPath: "/tmp/a.zip")
    let entry = ArchiveURL.url(archiveFile: zip, innerPath: "notes.txt")
    let dropped = await DragDrop.extract(from: [DragDrop.provider(for: [entry]) { $0 }])
    XCTAssertEqual(dropped.urls, [entry])
    XCTAssertTrue(dropped.isInternal)
    XCTAssertNil(dropped.tabID)
  }

  @MainActor
  func testAPayloadTellsWhereTheItemsComeFrom() throws {
    let board = NSPasteboard(name: .init("ocelot-test-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    func origin(of url: URL, payload: Bool = true) throws -> DragDrop.Origin {
      let item = NSPasteboardItem()
      item.setString(url.absoluteString, forType: .fileURL)
      if payload {
        item.setData(
          try XCTUnwrap(DragDrop.encodeInternal([url], allowing: DragDrop.ownOperations)),
          forType: NSPasteboard.PasteboardType(DragDrop.pathsType.identifier))
      }
      board.clearContents()
      board.writeObjects([item])
      return DragDrop.origin(of: board)
    }
    let file = URL(fileURLWithPath: "/tmp/a.txt")
    let entry = ArchiveURL.url(archiveFile: URL(fileURLWithPath: "/tmp/x.zip"), innerPath: "a.txt")
    XCTAssertEqual(try origin(of: file), .ownFiles(first: file))
    XCTAssertEqual(try origin(of: entry), .ownArchive)
    let onServer = try XCTUnwrap(URL(string: "davs://host/a.txt"))
    XCTAssertEqual(try origin(of: onServer), .ownServer)
    for place in ["place:/server/smb/nas.local", "smb://nas.local/Media"] {
      XCTAssertEqual(try origin(of: try XCTUnwrap(URL(string: place))), .ownPlace, place)
    }
    XCTAssertEqual(try origin(of: file, payload: false), .otherApp)
  }
}
