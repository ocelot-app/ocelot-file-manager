import XCTest

final class FileNameKeyTests: XCTestCase {
  var sandbox: Sandbox!

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Pairs a volume that folds case stores as one file, and pairs it keeps apart.
  private let oneFile: [(String, String)] = [
    ("ß", "ss"), ("ẞ", "SS"), ("ﬁ", "fi"), ("ﬀ", "ff"), ("ς", "σ"), ("µ", "μ"),
    ("\u{212A}", "k"), ("caf\u{00E9}", "cafe\u{0301}"), ("Y", "y"),
  ]
  private let twoFiles: [(String, String)] = [
    ("İ", "i"), ("ı", "i"), ("Ａ", "a"), ("①", "1"), ("a", "b"),
  ]

  func testCaseIsFoldedTheFullUnicodeWayNotJustLowercased() {
    for (first, second) in oneFile {
      XCTAssertEqual(
        FileNameKey.key(first, caseSensitive: false), FileNameKey.key(second, caseSensitive: false),
        "\(first) and \(second) are one name")
    }
    for (first, second) in twoFiles {
      XCTAssertNotEqual(
        FileNameKey.key(first, caseSensitive: false), FileNameKey.key(second, caseSensitive: false),
        "\(first) and \(second) are two names")
    }
  }

  /// The keys are only right if the disk agrees with them.
  func testTheKeysAgreeWithTheVolume() throws {
    guard try sandbox.isCaseInsensitive() else {
      throw XCTSkip("the sandbox volume tells case apart")
    }
    for (first, second) in oneFile + twoFiles {
      let folder = try sandbox.dir(UUID().uuidString)
      try sandbox.file("x\(first).txt", in: folder)
      let sameOnDisk = sandbox.exists(folder.appendingPathComponent("x\(second).txt"))
      let sameKey =
        FileNameKey.key(first, caseSensitive: false)
        == FileNameKey.key(second, caseSensitive: false)
      XCTAssertEqual(sameKey, sameOnDisk, "\(first) / \(second)")
    }
  }

  func testACaseSensitiveVolumeStillJoinsUnicodeForms() {
    XCTAssertEqual(
      FileNameKey.key("caf\u{00E9}", caseSensitive: true),
      FileNameKey.key("cafe\u{0301}", caseSensitive: true))
    XCTAssertNotEqual(
      FileNameKey.key("Y", caseSensitive: true), FileNameKey.key("y", caseSensitive: true))
    XCTAssertNotEqual(
      FileNameKey.key("ß", caseSensitive: true), FileNameKey.key("ss", caseSensitive: true))
  }

  func testFirstClashNamesBothAndIgnoresDistinctNames() throws {
    let clash = try XCTUnwrap(FileNameKey.firstClash(in: ["a.txt", "Straße.txt", "STRASSE.txt"]))
    XCTAssertEqual(clash.first, "Straße.txt")
    XCTAssertEqual(clash.second, "STRASSE.txt")
    XCTAssertNil(FileNameKey.firstClash(in: ["a.txt", "b/a.txt", "İ", "i"]))
    XCTAssertNil(FileNameKey.firstClash(in: []))
  }

  // MARK: Servers

  /// A server keeps `Report.pdf` and `report.pdf` apart; on a Mac the
  /// second would replace the first, so it comes down as a free name.
  func testAFolderDownloadGivesTheLaterOfTwoNamesForOneFileAFreeName() async throws {
    let folder = try XCTUnwrap(URL(string: "s3://bucket/dir/"))
    let local = sandbox.root.appendingPathComponent("download", isDirectory: true)
    let files = ["Report.pdf", "report.pdf", "Report 2.pdf", "Straße.txt", "Strasse.txt"]
    let items =
      files.map { name in
        FileItem(url: folder.appendingPathComponent(name), name: name, isDirectory: false)
      }
      + ["Docs", "docs"].map { name in
        FileItem(
          url: folder.appendingPathComponent(name, isDirectory: true), name: name,
          isDirectory: true)
      }
    var walk = RemoteTransfers.DownloadWalk()
    try await RemoteTransfers.download(
      folder, to: local, walk: &walk, list: { listed in listed == folder ? items : [] },
      fetchFile: { remote, target in
        // Each file holds its server name: a replaced one would show.
        try Data(remote.lastPathComponent.utf8).write(to: target, options: .withoutOverwriting)
        return true
      }, sizeOnServer: { _ in nil })

    XCTAssertEqual(
      walk.renamed,
      [
        RenamedItem(original: "report.pdf", local: "report 3.pdf", keptBy: "Report.pdf"),
        RenamedItem(original: "Strasse.txt", local: "Strasse 2.txt", keptBy: "Straße.txt"),
        RenamedItem(original: "docs", local: "docs 2", keptBy: "Docs"),
      ],
      "a listed “Report 2.pdf” keeps its own name")
    let onDisk = try FileManager.default.contentsOfDirectory(atPath: local.path)
    XCTAssertEqual(onDisk.count, items.count, "every item has a file of its own")
    let expected = [
      "Report.pdf": "Report.pdf", "report 3.pdf": "report.pdf", "Report 2.pdf": "Report 2.pdf",
      "Strasse 2.txt": "Strasse.txt",
    ]
    for (name, body) in expected {
      let data = try Data(contentsOf: local.appendingPathComponent(name))
      XCTAssertEqual(String(decoding: data, as: UTF8.self), body, name)
    }
  }

  func testANameThatIsTakenByNobodyIsKept() {
    let folder = URL(fileURLWithPath: "/tmp/ocelot-names", isDirectory: true)
    let items = ["a.txt", "b.txt", "İ.txt", "i.txt"].map { name in
      FileItem(url: folder.appendingPathComponent(name), name: name, isDirectory: false)
    }
    XCTAssertEqual(
      RemoteTransfers.localNames(for: items, in: folder).map(\.name),
      ["a.txt", "b.txt", "İ.txt", "i.txt"])
  }

  func testAnUploadNamePassesOverEveryNameThatIsOneFileOnAMac() throws {
    let folder = try XCTUnwrap(URL(string: "s3://bucket/dir/"))
    let chosen = RemoteTransfers.uniqueURL(
      for: "Strasse.txt", in: folder, isDirectory: false, taken: ["Straße.txt"])
    XCTAssertEqual(chosen.lastPathComponent, "Strasse 2.txt")
    let free = RemoteTransfers.uniqueURL(
      for: "i.txt", in: folder, isDirectory: false, taken: ["İ.txt"])
    XCTAssertEqual(free.lastPathComponent, "i.txt")
  }
}
