import XCTest

/// A volume's root, the system's folders, the home folder and the folders
/// macOS makes in it are never trashed, deleted, moved or renamed; what is
/// inside them, links pointing at them and look-alikes elsewhere stay ordinary.
/// The home here is a stand-in in the sandbox; the real system paths are
/// only asked about, never acted on.
final class EssentialFoldersTests: XCTestCase {
  var sandbox: Sandbox!
  var home: URL!
  let ops = FileOperations()

  override func setUpWithError() throws {
    sandbox = try Sandbox()
    home = try sandbox.dir("home")
    EssentialFolders.testHome = home
  }

  override func tearDown() {
    EssentialFolders.testHome = nil
    sandbox.tearDown()
  }

  private func assertRefused(
    _ work: () throws -> Void, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(try work(), file: file, line: line) { error in
      guard case .essentialFolder? = error as? FileOperationError else {
        return XCTFail("expected essentialFolder, got \(error)", file: file, line: line)
      }
    }
  }

  func testTheSystemsOwnFoldersAreEssential() {
    XCTAssertEqual(EssentialFolders.kind(of: URL(fileURLWithPath: "/")), .volume)
    for path in ["/System", "/Applications", "/Library", "/Users", "/usr", "/private/var"] {
      XCTAssertEqual(EssentialFolders.kind(of: URL(fileURLWithPath: path)), .system, path)
    }
    XCTAssertNil(EssentialFolders.kind(of: URL(fileURLWithPath: "/tmp")), "a link is only a link")
  }

  /// Judged by path, without reading the folders (macOS would ask for access).
  func testTheRealHomeAndItsFoldersAreEssential() {
    EssentialFolders.testHome = nil
    let real = StandardLocations.home
    XCTAssertEqual(EssentialFolders.kind(of: real), .system)
    for name in ["Desktop", "Documents", "Downloads", "Library", "Pictures"] {
      XCTAssertEqual(EssentialFolders.kind(of: real.appendingPathComponent(name)), .system, name)
    }
  }

  func testHomeAndItsFoldersAreNeitherTrashedNorDeletedNorRenamedNorMoved() throws {
    let documents = try sandbox.dir("Documents", in: home)
    try sandbox.file("letter.txt", in: documents)
    let ordinary = try sandbox.file("notes.txt", in: home)
    let elsewhere = try sandbox.dir("elsewhere")

    assertRefused { _ = try ops.trash([ordinary, documents]) }
    XCTAssertTrue(sandbox.exists(ordinary), "refused before anything was trashed")
    assertRefused { try ops.deletePermanently([documents]) }
    assertRefused { _ = try ops.rename(documents, to: "Papers") }
    assertRefused { _ = try ops.move([documents], into: elsewhere) }
    assertRefused { _ = try ops.trash([home]) }
    XCTAssertTrue(sandbox.exists(documents.appendingPathComponent("letter.txt")))
  }

  func testWhatIsInsideAndLookAlikesElsewhereAreOrdinary() throws {
    let documents = try sandbox.dir("Documents", in: home)
    let letter = try sandbox.file("letter.txt", in: documents)
    let project = try sandbox.dir("Project", in: home)
    let lookAlike = try sandbox.dir("Documents", in: project)
    XCTAssertEqual(try ops.trash([letter, lookAlike]).count, 2)
    XCTAssertEqual(try ops.trash([project]).count, 1)
  }

  /// The folders macOS keeps in ~/Library stay; what is in them, and the
  /// folders apps make there, are ordinary.
  func testLibrarysSystemFoldersStayAndTheirContentsDoNot() throws {
    let library = try sandbox.dir("Library", in: home)
    let support = try sandbox.dir("Application Support", in: library)
    let leftover = try sandbox.dir("OldApp", in: support)
    let appMade = try sandbox.dir("SomeVendor", in: library)
    let keychains = try sandbox.dir("Keychains", in: library)
    assertRefused { _ = try ops.trash([support]) }
    assertRefused { _ = try ops.rename(keychains, to: "Keys") }
    XCTAssertEqual(try ops.trash([leftover, appMade]).count, 2)
  }

  /// APFS finds ~/documents as ~/Documents, in either Unicode form.
  func testHomeFolderNamesMatchWithoutCase() {
    XCTAssertEqual(EssentialFolders.kind(of: home.appendingPathComponent("DOCUMENTS")), .system)
    XCTAssertEqual(EssentialFolders.kind(of: home.appendingPathComponent("music")), .system)
    XCTAssertNil(EssentialFolders.kind(of: home.appendingPathComponent("Documents 2")))
  }

  /// The startup disk shows home's folders twice: `/Users/x` is also
  /// `/System/Volumes/Data/Users/x`. Both spellings are refused, and an
  /// ordinary folder under the long one stays ordinary (not a volume).
  func testHomeAndItsFoldersAreEssentialThroughTheDataVolume() throws {
    let documents = try sandbox.dir("Documents", in: home)
    let keychains = try sandbox.dir("Keychains", in: try sandbox.dir("Library", in: home))
    let project = try sandbox.dir("Project", in: home)
    let viaData = { (url: URL) in URL(fileURLWithPath: "/System/Volumes/Data" + Self.real(url)) }
    guard FSIdentity.isSameFile(viaData(home), home) else {
      throw XCTSkip("the sandbox is not on the startup disk's data volume")
    }
    XCTAssertEqual(EssentialFolders.kind(of: viaData(home)), .system)
    XCTAssertEqual(EssentialFolders.kind(of: viaData(documents)), .system)
    XCTAssertEqual(EssentialFolders.kind(of: viaData(keychains)), .system)
    XCTAssertNil(EssentialFolders.kind(of: viaData(project)))
    assertRefused { _ = try ops.trash([viaData(documents)]) }
    assertRefused { try ops.deletePermanently([viaData(keychains)]) }
    assertRefused { _ = try ops.trash([viaData(home)]) }
    XCTAssertTrue(sandbox.exists(documents))
    XCTAssertTrue(sandbox.exists(keychains))
  }

  /// Only asked about: the real home is never acted on.
  func testTheRealHomesFoldersAreEssentialThroughTheDataVolume() {
    EssentialFolders.testHome = nil
    let data = URL(fileURLWithPath: "/System/Volumes/Data" + Self.real(StandardLocations.home))
    XCTAssertEqual(EssentialFolders.kind(of: data), .system)
    for name in ["Desktop", "Documents", "Library"] {
      XCTAssertEqual(EssentialFolders.kind(of: data.appendingPathComponent(name)), .system, name)
    }
  }

  /// The home folder typed in another case is still the home folder.
  func testTheHomeFolderItselfMatchesWithoutCase() throws {
    guard try sandbox.isCaseInsensitive() else { throw XCTSkip("case-sensitive volume") }
    let shouted = home.deletingLastPathComponent().appendingPathComponent("HOME")
    XCTAssertEqual(EssentialFolders.kind(of: shouted), .system)
    XCTAssertEqual(EssentialFolders.kind(of: shouted.appendingPathComponent("Documents")), .system)
  }

  private static func real(_ url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { path in
      guard let path, let resolved = realpath(path, nil) else { return url.path }
      defer { free(resolved) }
      return String(cString: resolved)
    }
  }

  /// A link to Documents is only a link: removing it removes the link alone.
  func testALinkPointingAtAnEssentialFolderMayGo() throws {
    let documents = try sandbox.dir("Documents", in: home)
    try sandbox.file("letter.txt", in: documents)
    let pointer = sandbox.root.appendingPathComponent("docs-link")
    try FileManager.default.createSymbolicLink(at: pointer, withDestinationURL: documents)
    XCTAssertNil(EssentialFolders.kind(of: pointer))
    try ops.deletePermanently([pointer])
    XCTAssertTrue(sandbox.exists(documents.appendingPathComponent("letter.txt")))
  }

  /// A path through a linked folder still names home's Documents.
  func testAPathThroughALinkedFolderIsJudgedByWhereItLeads() throws {
    try sandbox.dir("Documents", in: home)
    let viaLink = sandbox.root.appendingPathComponent("home-link")
    try FileManager.default.createSymbolicLink(at: viaLink, withDestinationURL: home)
    XCTAssertEqual(EssentialFolders.kind(of: viaLink.appendingPathComponent("Documents")), .system)
  }

  func testAMoveOfAnEssentialFolderIsRejectedAndACopyIsNot() throws {
    let documents = try sandbox.dir("Documents", in: home)
    let dest = try sandbox.dir("dest")
    let move = ConflictScanner().scan(kind: .move, sources: [documents], destination: dest)
    XCTAssertTrue(move.steps.isEmpty)
    XCTAssertEqual(move.rejected.map(\.source), [documents])
    let copy = ConflictScanner().scan(kind: .copy, sources: [documents], destination: dest)
    XCTAssertEqual(copy.steps.count, 1)
  }

  /// Pasting a folder named Documents into home and choosing Replace must
  /// not trash home's Documents: the clash is reported, nothing changes.
  func testReplaceNeverTrashesAnEssentialFolder() async throws {
    let documents = try sandbox.dir("Documents", in: home)
    try sandbox.file("letter.txt", in: documents)
    let incoming = try sandbox.dir("Documents", in: try sandbox.dir("incoming"))
    let before = treeSnapshot(home)

    let plan = ConflictScanner().scan(kind: .copy, sources: [incoming], destination: home)
    let conflict = try XCTUnwrap(plan.conflicts.first)
    let record = try await OperationEngine().execute(
      plan: plan, resolutions: [conflict.id: .replace], mergePolicy: .skip
    ) { _ in }
    XCTAssertEqual(record.trashed, [])
    XCTAssertEqual(record.failures.map(\.source), [incoming])
    XCTAssertEqual(treeSnapshot(home), before)
  }
}
