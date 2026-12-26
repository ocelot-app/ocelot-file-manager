import XCTest

/// The menu of a sidebar row, entry by entry. It must match the pane's menu
/// for the same item, except where a row is a bookmark, a system folder or
/// no folder at all.
@MainActor
final class TreeMenuLayoutTests: XCTestCase {
  private var harness: PaneHarness!
  private var registry: CommandRegistry!
  private var home: URL!
  private var place: URL!
  private var folder: URL!

  override func setUp() async throws {
    harness = try PaneHarness()
    registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    home = try harness.dir("home")
    EssentialFolders.testHome = home
    place = try harness.dir("place")
    folder = try harness.dir("Work", in: place)
    try harness.file("inside.txt", in: folder)  // an empty folder cannot be zipped
  }

  override func tearDown() async throws {
    EssentialFolders.testHome = nil
    harness.tearDown()
  }

  private static let folderMenu: [[SelectionMenuEntry]] = [
    [.command(.openInNewTab), .command(.open), .command(.quickLook)],
    [.command(.compress), .command(.makeAlias)],
    [.command(.addToFavorites)],
    [.command(.cut), .command(.copy)],
    [.command(.rename), .command(.moveToTrash)],
    [.command(.getInfo), .tags],
  ]
  private static let changing: Set<SelectionMenuEntry> = [
    .command(.cut), .command(.rename), .command(.moveToTrash), .command(.deletePermanently),
  ]

  private func subject(
    _ url: URL, role: TreeSubject.Role = .item, facts: TreeSubject.Facts? = nil
  ) throws -> TreeSubject {
    let values = try url.resourceValues(forKeys: Set(DirectoryLoader.resourceKeys))
    let item = DirectoryLoader.item(url, values: values)
    return TreeSubject(
      item: item, entry: PaneModel.enterURL(for: item), role: role, facts: facts)
  }

  private func menu(
    _ subject: TreeSubject, _ pane: PaneModel,
    _ alternates: SelectionMenuLayout.Alternates = .init()
  ) -> [[SelectionMenuEntry]] {
    SelectionMenuLayout.sections(
      registry: registry, pane: pane, tree: subject, alternates: alternates)
  }

  // MARK: Every command has an answer for a row

  func testEveryContextMenuCommandHasATreeVersion() {
    let ids = CommandSection.allCases.flatMap { registry.contextCommands(in: $0) }.map(\.id)
    XCTAssertFalse(ids.isEmpty)
    for id in ids { XCTAssertNotNil(registry.treeCommands[id], id.rawValue) }
  }

  func testTheMenuEqualsThePanesForTheSameItem() async throws {
    _ = try harness.zip(folder, as: "place/c.zip")
    _ = try FileOperations().createAlias(to: folder, in: place)
    try FileManager.default.createSymbolicLink(
      at: place.appendingPathComponent("link"), withDestinationURL: folder)
    let pane = await harness.pane(at: place)
    XCTAssertEqual(pane.items.count, 4)
    for item in pane.items {
      let row = try subject(item.url)
      let expected = SelectionMenuLayout.sections(registry: registry, pane: pane, selection: [item])
      XCTAssertEqual(menu(row, pane), expected, item.name)
    }
  }

  // MARK: The pane's state does not matter

  func testThePaneChangesNothingInTheMenu() async throws {
    for name in ["a.txt", "b.txt", "c.txt"] { try harness.file(name) }
    let pane = await harness.pane()
    let row = try subject(folder)
    XCTAssertEqual(menu(row, pane), Self.folderMenu)
    pane.selection = Set(pane.items.map(\.id))
    XCTAssertEqual(menu(row, pane), Self.folderMenu)
    XCTAssertEqual(registry.title(for: .rename, tree: row, pane: pane), "Rename")
    XCTAssertTrue(registry.isEnabled(.rename, tree: row, pane: pane))

    let archive = try harness.zip(folder, as: "c.zip")
    pane.navigate(to: ArchiveURL.root(of: archive))
    await pane.reloadAndWait()
    XCTAssertTrue(pane.isInsideArchive)
    XCTAssertEqual(menu(row, pane), Self.folderMenu)
  }

  func testAnOperationDimsCommandsAndRemovesNone() async throws {
    let pane = await harness.pane()
    let row = try subject(folder)
    pane.isMutating = true
    XCTAssertEqual(menu(row, pane), Self.folderMenu)
    XCTAssertFalse(registry.isEnabled(.moveToTrash, tree: row, pane: pane))
    pane.isMutating = false
  }

  // MARK: Rows that must stay

  func testBookmarksAndSystemRowsHaveNothingThatRemovesOrRenames() async throws {
    let documents = try harness.dir("Documents", in: home)
    let pane = await harness.pane()
    let rows = [
      try subject(folder, role: .bookmark), try subject(folder, role: .system),
      try subject(documents), try subject(home, role: .system),
      try subject(URL(fileURLWithPath: "/"), role: .system),
    ]
    for row in rows {
      for shift in [false, true] {
        let entries = menu(row, pane, .init(deletesPermanently: shift)).flatMap { $0 }
        XCTAssertTrue(Self.changing.isDisjoint(with: entries), "\(row.item.name) \(entries)")
        XCTAssertTrue(entries.contains(.command(.copy)), row.item.name)
        XCTAssertEqual(entries.contains(.tags), row.item.url.path != "/", row.item.name)
      }
    }
  }

  /// The rule is about the folder itself, not about what lies in it.
  func testAFolderInsideAProtectedOneHasTheFullMenu() async throws {
    let work = try harness.dir("Work", in: try harness.dir("Documents", in: home))
    let pane = await harness.pane()
    XCTAssertEqual(menu(try subject(work), pane), Self.folderMenu)
  }

  func testPlacesThatAreNoFoldersOnlyOpen() async throws {
    let pane = await harness.pane()
    let open: [SelectionMenuEntry] = [.command(.openInNewTab), .command(.open)]
    XCTAssertEqual(menu(try subject(folder, role: .list), pane), [open])
    XCTAssertEqual(menu(try subject(folder, role: .trash), pane), [open, [.command(.getInfo)]])
  }

  // MARK: Keys, clipboard, writability

  func testHeldKeysSwapTheirCommands() async throws {
    let entries = menu(
      try subject(folder), await harness.pane(),
      .init(deletesPermanently: true, opensInNewWindow: true)
    ).flatMap { $0 }
    XCTAssertTrue(entries.contains(.command(.openInNewWindow)))
    XCTAssertTrue(entries.contains(.command(.deletePermanently)))
    XCTAssertFalse(entries.contains(.command(.moveToTrash)))
  }

  func testPasteFollowsTheClipboardAndTheRowsFolder() async throws {
    let pane = await harness.pane()
    let paste: [SelectionMenuEntry] = [
      .command(.paste), .command(.pasteAlias), .command(.pasteSymbolicLink),
    ]
    harness.clipboard.copy([try harness.file("a.txt")])
    let open = menu(try subject(folder), pane).flatMap { $0 }
    XCTAssertTrue(Set(paste).isSubset(of: open))
    let closed = menu(
      try subject(folder, facts: .init(holderWritable: true, entryWritable: false)), pane
    ).flatMap { $0 }
    XCTAssertTrue(Set(paste).isDisjoint(with: closed))
  }

  func testNewItemsNeedTheFolderHoldingTheRow() async throws {
    let row = try subject(folder, facts: .init(holderWritable: false, entryWritable: true))
    let entries = menu(row, await harness.pane()).flatMap { $0 }
    XCTAssertFalse(entries.contains(.command(.compress)))
    XCTAssertFalse(entries.contains(.command(.makeAlias)))
    XCTAssertTrue(entries.contains(.command(.copy)))
  }

  func testAPluginIsToldAboutTheRowAndTheFolderHoldingIt() async throws {
    let pane = await harness.pane()
    let context = registry.context(for: try subject(folder), pane: pane)
    XCTAssertEqual(context.selectionPaths, [folder.path])
    XCTAssertEqual(context.directoryPath, place.standardizedFileURL.path)
  }
}
