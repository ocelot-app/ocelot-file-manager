import XCTest

/// The selection context menu as a whole: every kind of subject gets the
/// exact entries listed here, in order, whatever the pane has selected. A
/// change to the menu must change an expectation below; a command that no
/// subject can reach fails `testEveryContextMenuCommandIsReachable`.
@MainActor
final class SelectionMenuLayoutTests: XCTestCase {
  private var harness: PaneHarness!
  private var registry: CommandRegistry!

  override func setUp() async throws {
    harness = try PaneHarness()
    registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
  }

  override func tearDown() async throws {
    harness.tearDown()
  }

  /// A folder the system needs refuses Cut, Rename and Move to Trash, so its
  /// menu does not offer them, alone or among others; its tags can change.
  func testAProtectedFolderIsNotOfferedWhatItRefuses() async throws {
    let home = try harness.dir("home")
    EssentialFolders.testHome = home
    defer { EssentialFolders.testHome = nil }
    try harness.dir("Documents", in: home)
    try harness.dir("Work", in: home)
    let pane = await harness.pane(at: home)
    let refused: Set<SelectionMenuEntry> = [
      .command(.cut), .command(.rename), .command(.moveToTrash), .command(.deletePermanently),
    ]
    for subject in [["Documents"], ["Documents", "Work"]] {
      let entries = SelectionMenuLayout.sections(
        registry: registry, pane: pane, selection: try items(subject, in: pane),
        alternates: .init(deletesPermanently: subject.count == 1)
      ).flatMap { $0 }
      XCTAssertTrue(refused.isDisjoint(with: entries), "\(entries)")
      XCTAssertTrue(entries.contains(.tags) && entries.contains(.command(.copy)))
    }
    let work = SelectionMenuLayout.sections(
      registry: registry, pane: pane, selection: try items(["Work"], in: pane))
    XCTAssertEqual(work, Self.folderMenu)
  }

  // MARK: Expected menus

  private static let fileMenu: [[SelectionMenuEntry]] = [
    [.command(.open), .openWith, .command(.quickLook)],
    [.command(.compress), .command(.makeAlias)],
    [.command(.cut), .command(.copy)],
    [.command(.rename), .command(.moveToTrash)],
    [.command(.getInfo), .tags],
  ]

  private static let folderMenu: [[SelectionMenuEntry]] = [
    [.command(.openInNewTab), .command(.open), .command(.quickLook)],
    [.command(.compress), .command(.makeAlias)],
    [.command(.addToFavorites)],
    [.command(.cut), .command(.copy)],
    [.command(.rename), .command(.moveToTrash)],
    [.command(.getInfo), .tags],
  ]

  /// A plain listing with a.txt, b.txt, Folder/ (with a file), c.zip and Doc.rtfd.
  private func listing() async throws -> PaneModel {
    try harness.file("a.txt")
    try harness.file("b.txt")
    let folder = try harness.dir("Folder")
    try harness.file("inside.txt", in: folder)
    _ = try harness.zip(folder, as: "c.zip")
    try harness.file("TXT.rtf", in: try harness.dir("Doc.rtfd"))
    return await harness.pane()
  }

  private func items(_ names: [String], in pane: PaneModel) throws -> [FileItem] {
    try names.map { name in try XCTUnwrap(pane.items.first { $0.name == name }, name) }
  }

  /// The menu for `subject` with the subject selected, with nothing selected
  /// and with another item selected (a right-click in the icon view, the
  /// gallery or search results leaves the selection as it was): all three
  /// must be `expected`.
  private func assertMenu(
    for subject: [FileItem], in pane: PaneModel, is expected: [[SelectionMenuEntry]],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let subjectIDs = Set(subject.map(\.id))
    let other = pane.items.first { !subjectIDs.contains($0.id) }
    let selections: [(String, Set<FileItem.ID>)] = [
      ("subject selected", subjectIDs), ("nothing selected", []),
      ("another item selected", other.map { [$0.id] } ?? []),
    ]
    for (label, selection) in selections {
      pane.selection = selection
      let sections = SelectionMenuLayout.sections(
        registry: registry, pane: pane, selection: subject)
      XCTAssertEqual(
        sections, expected, "\(subject.map(\.name)), \(label)", file: file, line: line)
    }
  }

  // MARK: Subjects

  func testAFileGetsOpenWith() async throws {
    let pane = try await listing()
    assertMenu(for: try items(["a.txt"], in: pane), in: pane, is: Self.fileMenu)
  }

  func testAPackageIsAFile() async throws {
    let pane = try await listing()
    assertMenu(for: try items(["Doc.rtfd"], in: pane), in: pane, is: Self.fileMenu)
  }

  func testAFolderGetsNoOpenWith() async throws {
    let pane = try await listing()
    assertMenu(for: try items(["Folder"], in: pane), in: pane, is: Self.folderMenu)
  }

  /// An archive opens like a folder (in a tab too) and is still a file:
  /// another app may open it.
  func testAnArchiveOffersExtractAndOpenWith() async throws {
    let pane = try await listing()
    var expected = Self.fileMenu
    expected[0] = [.command(.openInNewTab), .command(.open), .openWith, .command(.quickLook)]
    expected[1] = [
      .command(.compress), .command(.extractHere), .command(.extractTo), .command(.makeAlias),
    ]
    assertMenu(for: try items(["c.zip"], in: pane), in: pane, is: expected)
  }

  func testSeveralFilesShareOpenWithAndBatchRename() async throws {
    let pane = try await listing()
    let subject = try items(["a.txt", "b.txt"], in: pane)
    assertMenu(for: subject, in: pane, is: Self.fileMenu)
    XCTAssertEqual(
      registry.title(for: .rename, pane: pane, selection: subject), "Rename 2 Items…")
  }

  func testAFileAndAFolderGetNoOpenWith() async throws {
    let pane = try await listing()
    var expected = Self.folderMenu
    expected.remove(at: 2)  // Add to Favorites takes folders only
    assertMenu(for: try items(["a.txt", "Folder"], in: pane), in: pane, is: expected)
  }

  func testFilesOnTheClipboardAddThePasteCommands() async throws {
    let pane = try await listing()
    let subject = try items(["a.txt"], in: pane)
    harness.clipboard.copy(subject.map(\.url))
    var expected = Self.fileMenu
    expected[2] = [
      .command(.cut), .command(.copy), .command(.paste), .command(.pasteAlias),
      .command(.pasteSymbolicLink),
    ]
    assertMenu(for: subject, in: pane, is: expected)
  }

  func testShiftTurnsDeleteIntoDeletePermanently() async throws {
    let pane = try await listing()
    let subject = try items(["a.txt"], in: pane)
    let sections = SelectionMenuLayout.sections(
      registry: registry, pane: pane, selection: subject,
      alternates: .init(deletesPermanently: true))
    XCTAssertEqual(sections[3], [.command(.rename), .command(.deletePermanently)])
  }

  /// Open in New Window is the File menu's; ⌥ shows it in New Tab's place.
  func testOptionTurnsNewTabIntoNewWindow() async throws {
    let pane = try await listing()
    let subject = try items(["Folder"], in: pane)
    let sections = SelectionMenuLayout.sections(
      registry: registry, pane: pane, selection: subject,
      alternates: .init(opensInNewWindow: true))
    XCTAssertEqual(
      sections[0], [.command(.openInNewWindow), .command(.open), .command(.quickLook)])
    XCTAssertTrue(registry.isEnabled(.openInNewWindow, pane: pane, selection: subject))
    let file = SelectionMenuLayout.sections(
      registry: registry, pane: pane, selection: try items(["a.txt"], in: pane),
      alternates: .init(opensInNewWindow: true))
    XCTAssertEqual(file, Self.fileMenu, "a file opens in no tab, so in no window either")
  }

  func testAnArchiveEntryGetsNoFileSystemCommands() async throws {
    let src = try harness.dir("src")
    try harness.file("a.txt", in: src)
    try harness.file("b.txt", in: src)
    let zip = try harness.zip(src, as: "x.zip")
    let pane = await harness.pane()
    pane.navigate(to: ArchiveURL.root(of: zip))
    let listed = await waitUntil { !pane.isLoading && pane.items.count == 2 }
    XCTAssertTrue(listed)
    assertMenu(
      for: try items(["a.txt"], in: pane), in: pane,
      is: [[.command(.open), .command(.quickLook)], [.command(.copy)], [.command(.getInfo)]])
  }

  /// Compress and Make Alias would put the new item into the folder that
  /// was searched, where the results do not show it: they are not offered.
  func testASearchResultOpensItsFolderAndKeepsOpenWith() async throws {
    try harness.file("hit-1.txt", in: try harness.dir("one"))
    try harness.file("hit-2.txt", in: try harness.dir("two"))
    let pane = await harness.pane()
    pane.searchText = "hit"
    let found = await waitUntil {
      !pane.isSearchRunning && pane.items.count == 2
        && pane.items.allSatisfy { $0.name.hasPrefix("hit") }
    }
    XCTAssertTrue(found)
    var expected = Self.fileMenu
    expected[0] = [.command(.openInNewTab), .command(.open), .openWith, .command(.quickLook)]
    expected.removeAll { $0.contains(.command(.compress)) }
    assertMenu(for: try items(["hit-1.txt"], in: pane), in: pane, is: expected)
  }

  func testTitlesFollowTheSubjectNotTheSelection() async throws {
    let pane = try await listing()
    pane.selection = Set(try items(["a.txt", "b.txt"], in: pane).map(\.id))
    let subject = try items(["c.zip"], in: pane)
    XCTAssertEqual(registry.title(for: .rename, pane: pane, selection: subject), "Rename")
    XCTAssertTrue(registry.isEnabled(.rename, pane: pane, selection: subject))
  }

  // MARK: Integrity

  /// Every built-in context-menu command shows for at least one subject
  /// above: one that no subject reaches is a command lost from the menu.
  func testEveryContextMenuCommandIsReachable() async throws {
    let pane = try await listing()
    var subjects = try [["a.txt"], ["Folder"], ["c.zip"], ["a.txt", "b.txt"]].map {
      try items($0, in: pane)
    }
    harness.clipboard.copy(try items(["a.txt"], in: pane).map(\.url))
    subjects.append(try items(["b.txt"], in: pane))
    var shown: Set<SelectionMenuEntry> = []
    for subject in subjects {
      pane.selection = Set(subject.map(\.id))
      let sections = SelectionMenuLayout.sections(
        registry: registry, pane: pane, selection: subject)
      shown.formUnion(sections.joined())
    }
    let registered = CommandSection.allCases.flatMap {
      registry.contextCommands(in: $0).map { SelectionMenuEntry.command($0.id) }
    }
    let expected = Set(registered).union([.openWith, .tags])
    XCTAssertEqual(
      expected.subtracting(shown), [], "context-menu entries no subject shows")
  }
}
