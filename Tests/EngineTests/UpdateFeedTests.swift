import XCTest

final class UpdateFeedTests: XCTestCase {
  private let signer = UpdateTestSigner()

  private func read(_ file: Data) throws -> UpdateFeed {
    try UpdateFeed.read(file, expecting: UpdateFixtures.expectation, verifier: signer)
  }

  private func assertRefused(
    _ fields: [String: Any], as expected: UpdateError, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let feed = try signer.feedFile(fields)
    XCTAssertThrowsError(try read(feed), message, file: file, line: line) { error in
      XCTAssertEqual(error as? UpdateError, expected, message, file: file, line: line)
    }
  }

  func testASignedFeedReadsWithEveryField() throws {
    let archive = Data(repeating: 7, count: 40)
    let feed = try read(try signer.feedFile(UpdateFixtures.fields(archive: archive)))
    XCTAssertEqual(feed.version, try XCTUnwrap(AppVersion("2.0")))
    XCTAssertEqual(feed.minimumSystem, try XCTUnwrap(AppVersion("14.4")))
    XCTAssertEqual(feed.archive.url.absoluteString, UpdateFixtures.archiveAddress)
    XCTAssertEqual(feed.archive.size, 40)
    XCTAssertEqual(feed.archive.sha256, UpdateFixtures.sha256(archive))
    XCTAssertEqual(feed.notes, "- One fix\n- Another `fix`")
  }

  func testAChangedPayloadIsRefused() throws {
    let fields = UpdateFixtures.fields()
    let payload = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    let signature = try signer.key.signature(for: payload)
    var changed = fields
    changed["version"] = "9.0"
    let forged = try UpdateTestSigner.envelope(
      payload: try JSONSerialization.data(withJSONObject: changed, options: [.sortedKeys]),
      signature: signature)
    XCTAssertThrowsError(try read(forged)) {
      XCTAssertEqual($0 as? UpdateError, .signatureInvalid)
    }
  }

  func testAFeedSignedWithAnotherKeyIsRefused() throws {
    let stranger = UpdateTestSigner()
    let feed = try stranger.feedFile(UpdateFixtures.fields())
    XCTAssertThrowsError(try read(feed)) { XCTAssertEqual($0 as? UpdateError, .signatureInvalid) }
  }

  func testASignatureOfTheWrongLengthIsRefused() throws {
    let payload = try JSONSerialization.data(withJSONObject: UpdateFixtures.fields())
    for length in [0, 63, 65, 4_096] {
      let file = try UpdateTestSigner.envelope(
        payload: payload, signature: Data(repeating: 1, count: length))
      XCTAssertThrowsError(try read(file)) {
        XCTAssertEqual($0 as? UpdateError, .signatureInvalid)
      }
    }
  }

  func testAFileOverTheLimitIsRefusedBeforeItIsParsed() throws {
    var fields = UpdateFixtures.fields()
    fields["padding"] = String(repeating: "x", count: UpdateLimits.feedBytes)
    let file = try signer.feedFile(fields)
    XCTAssertThrowsError(try read(file)) { XCTAssertEqual($0 as? UpdateError, .feedTooLarge) }
  }

  func testGarbageIsNotAFeed() throws {
    let payload = try JSONSerialization.data(withJSONObject: UpdateFixtures.fields())
    let garbage: [Data] = [
      Data(), Data("not json".utf8), Data("[]".utf8), Data("{}".utf8),
      Data(#"{"payload": 1, "signature": 2}"#.utf8),
      Data(#"{"payload": "%%%", "signature": "%%%"}"#.utf8),
      Data(repeating: 0xFF, count: 512),
      try JSONSerialization.data(withJSONObject: ["payload": payload.base64EncodedString()]),
    ]
    for file in garbage {
      XCTAssertThrowsError(try read(file)) { XCTAssertEqual($0 as? UpdateError, .feedMalformed) }
    }
  }

  func testASignedPayloadThatIsNotAFeedIsMalformed() throws {
    let payload = Data("[1, 2, 3]".utf8)
    let file = try UpdateTestSigner.envelope(
      payload: payload, signature: try signer.key.signature(for: payload))
    XCTAssertThrowsError(try read(file)) { XCTAssertEqual($0 as? UpdateError, .feedMalformed) }
  }

  func testAFeedForAnotherAppEditionOrFormatIsRefused() throws {
    for (key, value) in [
      ("bundleID", "app.example.other"), ("channel", "direct"), ("format", 2),
    ] as [(String, Any)] {
      var fields = UpdateFixtures.fields()
      fields[key] = value
      try assertRefused(fields, as: .feedNotForThisApp, key)
    }
  }

  func testFieldsOutOfRangeAreMalformed() throws {
    let changes: [(String, Any)] = [
      ("version", "2.0-beta"), ("version", ""), ("minimumSystem", "fourteen"),
      ("notes", String(repeating: "n", count: UpdateLimits.notesBytes + 1)),
    ]
    for (key, value) in changes {
      var fields = UpdateFixtures.fields()
      fields[key] = value
      try assertRefused(fields, as: .feedMalformed, "\(key) = \(value)")
    }
    let archives: [[String: Any]] = [
      ["url": UpdateFixtures.archiveAddress, "size": 0, "sha256": UpdateFixtures.sha256(Data())],
      ["url": UpdateFixtures.archiveAddress, "size": -5, "sha256": UpdateFixtures.sha256(Data())],
      [
        "url": UpdateFixtures.archiveAddress, "size": UpdateLimits.archiveBytes + 1,
        "sha256": UpdateFixtures.sha256(Data()),
      ],
      ["url": UpdateFixtures.archiveAddress, "size": 3, "sha256": "abc"],
      [
        "url": UpdateFixtures.archiveAddress, "size": 3,
        "sha256": UpdateFixtures.sha256(Data()).uppercased(),
      ],
      ["url": "", "size": 3, "sha256": UpdateFixtures.sha256(Data())],
      ["url": UpdateFixtures.archiveAddress, "size": 1.5, "sha256": UpdateFixtures.sha256(Data())],
    ]
    for archive in archives {
      var fields = UpdateFixtures.fields()
      fields["archive"] = archive
      try assertRefused(fields, as: .feedMalformed, "\(archive)")
    }
  }

  func testAnArchiveOutsideTheSiteIsRefusedEvenWhenSigned() throws {
    let addresses = [
      "https://example.com/update.zip", "http://getocelot.app/downloads/update.zip",
      "https://getocelot.app.example.com/update.zip", "https://evilgetocelot.app/update.zip",
      "https://user:secret@getocelot.app/update.zip", "https://getocelot.app:8443/update.zip",
      "file:///tmp/update.zip", "ftp://getocelot.app/update.zip",
    ]
    for address in addresses {
      var fields = UpdateFixtures.fields()
      fields["archive"] = [
        "url": address, "size": 3, "sha256": UpdateFixtures.sha256(Data([1, 2, 3])),
      ]
      try assertRefused(fields, as: .addressNotAllowed, address)
    }
  }

  func testTheSiteAndItsSubdomainsAreAllowed() throws {
    let policy = UpdateURLPolicy.official
    for address in [
      "https://getocelot.app/updates/open.json", "https://GetOcelot.app/x",
      "https://downloads.getocelot.app/a.zip", "https://getocelot.app:443/a.zip",
    ] {
      XCTAssertTrue(policy.allows(try XCTUnwrap(URL(string: address))), address)
    }
  }

  func testAFolderPolicyKeepsToItsFolder() {
    let policy = UpdateURLPolicy.folder(URL(fileURLWithPath: "/tmp/ocelot-update-test/feed"))
    XCTAssertTrue(policy.allows(URL(fileURLWithPath: "/tmp/ocelot-update-test/feed/open.json")))
    XCTAssertFalse(policy.allows(URL(fileURLWithPath: "/tmp/ocelot-update-test/feed-other/a")))
    XCTAssertFalse(policy.allows(URL(fileURLWithPath: "/tmp/ocelot-update-test/feed/../a.zip")))
    XCTAssertFalse(policy.allows(URL(fileURLWithPath: "/tmp/ocelot-update-test/feed")))
    XCTAssertFalse(policy.allows(URL(string: "https://getocelot.app/updates/open.json")!))
  }
}
