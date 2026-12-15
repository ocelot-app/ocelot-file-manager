import XCTest

/// Links in the pane and the tree.
@MainActor
final class LinkBrowsingTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  @discardableResult
  private func link(_ name: String, to destination: String, in dir: URL? = nil) throws -> URL {
    try makeSymbolicLink(name, to: destination, in: dir ?? harness.root)
  }

  func testAFolderLinkIsEnteredAtTheLinksPathAndUpReselectsTheLink() async throws {
    let target = try harness.dir("elsewhere/Target")
    try harness.file("inside.txt", in: target)
    let link = try link("shortcut", to: target.path)
    let pane = await harness.pane()

    pane.open([link.path])
    let entered = await waitUntil { !pane.isLoading && pane.items.map(\.name) == ["inside.txt"] }
    XCTAssertTrue(entered)
    XCTAssertEqual(
      pane.currentURL.path, link.standardizedFileURL.path, "the breadcrumb keeps the link's path")
    XCTAssertEqual(
      pane.items.first?.url.deletingLastPathComponent().path, link.path,
      "items live under the link path too")

    pane.goUp()
    let back = await waitUntil { !pane.isLoading && pane.selection == [link.path] }
    XCTAssertTrue(back, "Up returns to the link's folder and selects the link, not the target")
  }

  func testABrokenLinkAsksInsteadOfOpeningAndOffersEditingSymlinksOnly() async throws {
    try link("dangling", to: "gone")
    let pane = await harness.pane()
    pane.open([harness.root.appendingPathComponent("dangling").path])
    XCTAssertEqual(pane.brokenLink?.item.name, "dangling")
    XCTAssertEqual(
      pane.currentURL.standardizedFileURL, harness.root.standardizedFileURL, "nothing was opened")

    let prompt = try XCTUnwrap(pane.brokenLink)
    pane.beginEditingLinkTarget(prompt.item)
    XCTAssertNil(pane.brokenLink)
    XCTAssertEqual(pane.linkTargetEdit?.text, "gone")

    try link("cycle", to: "cycle")
    await pane.reloadAndWait()
    pane.open([harness.root.appendingPathComponent("cycle").path])
    XCTAssertEqual(pane.brokenLink?.item.link?.target, .cycle)
  }

  func testFileLinksAreNotHandledAsSpecial() async throws {
    try harness.file("doc.txt")
    try link("doc link", to: "doc.txt")
    let pane = await harness.pane()
    let item = try XCTUnwrap(
      pane.item(withID: harness.root.appendingPathComponent("doc link").path))
    XCTAssertFalse(pane.openLink(item), "a live file link opens its target like the file itself")
    XCTAssertFalse(item.canEnter)
  }

  func testMakeAliasIsUndoableSelectedAndTheOnlyLinkTheMenusCreate() async throws {
    let folder = try harness.dir("Docs")
    let pane = await harness.pane()
    pane.selection = [folder.path]
    pane.makeAliasesOfSelection()
    let aliasPath = harness.root.appendingPathComponent("Docs alias").path
    let made = await waitUntil { pane.selection == [aliasPath] }
    XCTAssertTrue(made)
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "Make Alias"))"))
    let created = try XCTUnwrap(pane.item(withID: aliasPath))
    XCTAssertEqual(created.link?.kind, .alias)
    XCTAssertTrue(created.isLinkToFolder)

    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    XCTAssertNotNil(registry.descriptor(for: .makeAlias))
    XCTAssertNotNil(registry.descriptor(for: .pasteAlias))
  }

  func testPasteAsSymbolicLinkCreatesAbsoluteLinksOneUndoAndKeepsTheName() async throws {
    let target = try harness.dir("Projects")
    let file = try harness.file("notes.txt", in: target)
    let destination = try harness.dir("links")
    let pane = await harness.pane(at: destination)
    pane.createSymbolicLinks(to: [target, file], in: destination)
    let made = await waitUntil { pane.selection.count == 2 && !pane.isMutating }
    XCTAssertTrue(made, pane.alertMessage ?? "")
    let folderLink = destination.appendingPathComponent("Projects")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: folderLink.path),
      target.standardizedFileURL.path,
      "absolute target: the link keeps working when moved")
    XCTAssertEqual(pane.item(withID: folderLink.path)?.link?.kind, .symlink)
    XCTAssertTrue(pane.item(withID: folderLink.path)?.isLinkToFolder == true)
    XCTAssertEqual(
      harness.undo.undoMenuTitle,
      String(localized: "Undo \(String(localized: "Paste as Symbolic Link"))"))
    await harness.undo.undo()
    XCTAssertFalse(FSIdentity.exists(folderLink), "one Undo removes both links")
    XCTAssertFalse(FSIdentity.exists(destination.appendingPathComponent("notes.txt")))
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the originals are untouched")

    // Pasted beside the original: the name is taken, so keep-both numbering.
    let here = await harness.pane(at: harness.root)
    here.createSymbolicLinks(to: [target], in: harness.root)
    let numbered = await waitUntil {
      here.selection == [self.harness.root.appendingPathComponent("Projects 2").path]
        && !here.isMutating
    }
    XCTAssertTrue(numbered, "\(here.selection)")
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    XCTAssertEqual(registry.descriptor(for: .pasteSymbolicLink)?.placement, .contextMenu)
  }

  /// The QA path of the command: where it sits, what it makes, what opening it does.
  func testAPastedFolderLinkOpensAtItsOwnPathAndTheCommandFollowsPasteAlias() async throws {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    let clipboard = registry.contextCommands(in: .clipboard).map(\.id)
    let alias = try XCTUnwrap(clipboard.firstIndex(of: .pasteAlias))
    XCTAssertEqual(
      clipboard[alias + 1], .pasteSymbolicLink, "right after Paste Alias: \(clipboard)")

    let target = try harness.dir("Projects")
    try harness.file("readme.md", in: target)
    let links = try harness.dir("links")
    let pane = await harness.pane(at: links)
    pane.createSymbolicLinks(to: [target], in: links)
    let made = await waitUntil { pane.items.map(\.name) == ["Projects"] && !pane.isMutating }
    XCTAssertTrue(made, pane.alertMessage ?? "")
    let link = try XCTUnwrap(pane.items.first)
    XCTAssertEqual(link.link?.kind, .symlink)
    pane.open([link.id])
    let entered = await waitUntil { pane.items.map(\.name) == ["readme.md"] }
    XCTAssertTrue(entered, "the target's contents")
    XCTAssertEqual(
      pane.currentURL, links.appendingPathComponent("Projects").standardizedFileURL,
      "entered at the link's own path")
  }

  func testCommandOptionDropCreatesAliasesInsteadOfMoving() async throws {
    let source = try harness.file("photo.jpg", in: try harness.dir("from"))
    let destination = try harness.dir("to")
    let pane = await harness.pane(at: destination)
    var dropped = DroppedItems()
    dropped.urls = [source]
    dropped.isInternal = true
    XCTAssertTrue(pane.handleDrop(dropped, into: destination, asAliases: true))
    let made = await waitUntil { pane.items.map(\.name) == ["photo.jpg alias"] }
    XCTAssertTrue(made)
    XCTAssertEqual(pane.items.first?.link?.kind, .alias)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: source.path), "the original stays where it was")
  }

  func testDropsOntoAFolderLinkLandInTheTarget() throws {
    let target = try harness.dir("Real")
    let folderLink = FileItem(
      url: harness.root.appendingPathComponent("L"), isDirectory: false, isSymlink: true
    )
    .withLink(LinkInfo(kind: .symlink, rawTarget: target.path, targetURL: target, target: .folder))
    XCTAssertEqual(
      PaneModel.dropDestination(for: folderLink), folderLink.url,
      "a symlink path writes through to its target")
    let alias = FileItem(url: harness.root.appendingPathComponent("A"), isDirectory: false)
      .withLink(LinkInfo(kind: .alias, rawTarget: target.path, targetURL: target, target: .folder))
    XCTAssertEqual(
      PaneModel.dropDestination(for: alias), target,
      "an alias file cannot be written through: use the original")
    let broken = FileItem(url: harness.root.appendingPathComponent("B"), isDirectory: false)
      .withLink(LinkInfo(kind: .symlink, rawTarget: "x", targetURL: nil, target: .missing))
    XCTAssertNil(PaneModel.dropDestination(for: broken))
  }

  func testTheTreeExpandsFolderLinksButNotLoops() async throws {
    let target = try harness.dir("data/Real")
    try harness.dir("child", in: target)
    let folder = try harness.dir("browse")
    try link("toReal", to: target.path, in: folder)
    try link("toSelf", to: ".", in: folder)
    try harness.file("file.txt", in: folder)
    try link("toFile", to: "file.txt", in: folder)

    let pool = TreeWatcherPool()
    let node = TreeNode(url: folder, loader: TreeLoader(registry: harness.providers), pool: pool)
    let children = await node.loadedChildren()
    XCTAssertEqual(
      children.map(\.name).sorted(), ["toReal", "toSelf"], "file links stay out of the tree")
    let real = try XCTUnwrap(children.first { $0.name == "toReal" })
    XCTAssertFalse(real.isLeaf)
    XCTAssertEqual(real.url.path, folder.appendingPathComponent("toReal").standardizedFileURL.path)
    let grandchildren = await real.loadedChildren()
    XCTAssertEqual(grandchildren.map(\.name), ["child"])
    XCTAssertTrue(
      children.first { $0.name == "toSelf" }?.isLeaf ?? false,
      "a link to its own folder never expands")
  }

  /// A link next to its own target: two nodes, two ids (a shared id makes
  /// SwiftUI draw one row twice).
  func testAnAliasNextToItsOriginalIsASeparateTreeNode() async throws {
    let folder = try harness.dir("home")
    let downloads = try harness.dir("Downloads", in: folder)
    try harness.dir("inside", in: downloads)
    _ = try FileOperations().createAlias(to: downloads, in: folder)

    let pool = TreeWatcherPool()
    let node = TreeNode(url: folder, loader: TreeLoader(registry: harness.providers), pool: pool)
    let children = await node.loadedChildren()
    XCTAssertEqual(children.map(\.name), ["Downloads", "Downloads alias"])
    XCTAssertEqual(Set(children.map(\.id)).count, 2, "distinct ids: the alias keeps its own path")
    let alias = try XCTUnwrap(children.last)
    XCTAssertEqual(
      alias.id, folder.appendingPathComponent("Downloads alias").standardizedFileURL.path)
    XCTAssertEqual(
      alias.url.standardizedFileURL.path, downloads.standardizedFileURL.path,
      "but leads to the original")
    let inside = await alias.loadedChildren()
    XCTAssertEqual(inside.map(\.name), ["inside"])
  }

  func testInsideALinkedFolderMutationsAreAllowedAndLandInTheTarget() async throws {
    let target = try harness.dir("Real")
    let link = try link("Linked", to: target.path)
    let pane = await harness.pane(at: link)
    XCTAssertTrue(
      pane.directoryWritable, "stats follow the link: New Folder and Paste stay enabled")
    pane.createNewFolder()
    let made = await waitUntil {
      pane.items.contains { $0.name == String(localized: "untitled folder") }
    }
    XCTAssertTrue(made)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: target.appendingPathComponent(String(localized: "untitled folder")).path))
  }

  func testAnAliasFollowsARenamedOriginalWhenOpened() async throws {
    let original = try harness.dir("Original")
    let alias = try FileOperations().createAlias(to: original, in: harness.root)
    let renamed = harness.root.appendingPathComponent("Renamed")
    try FileManager.default.moveItem(at: original, to: renamed)
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: alias.path))
    XCTAssertEqual(item.link?.target, .missing, "the stored path is stale while listing")
    let resolved = try await PaneModel.resolveTarget(of: item)
    XCTAssertEqual(
      resolved?.url.resolvingSymlinksInPath().path, renamed.resolvingSymlinksInPath().path,
      "opening resolves the bookmark and finds the moved original")
    XCTAssertTrue(pane.openLink(item), "aliases always go through full resolution")
    let entered = await waitUntil { pane.currentURL.lastPathComponent == "Renamed" }
    XCTAssertTrue(entered)
  }

  func testALinkToAnArchiveEntersTheArchive() throws {
    let zip = harness.root.appendingPathComponent("bundle.zip")
    let item = FileItem(
      url: harness.root.appendingPathComponent("latest"), isDirectory: false, isSymlink: true
    )
    .withLink(
      LinkInfo(
        kind: .symlink, rawTarget: "bundle.zip", targetURL: zip, target: .file,
        targetContentType: "public.zip-archive"))
    XCTAssertTrue(item.canEnter)
    XCTAssertEqual(PaneModel.enterURL(for: item), ArchiveURL.root(of: zip))
  }

  func testAnUnreachableOrBrokenLinkExplainsItselfInsteadOfOpening() async throws {
    let pane = await harness.pane()
    let unreachable = FileItem(
      url: harness.root.appendingPathComponent("u"), isDirectory: false, isSymlink: true
    )
    .withLink(
      LinkInfo(
        kind: .symlink, rawTarget: "/x", targetURL: URL(fileURLWithPath: "/x"), target: .unreachable
      ))
    XCTAssertTrue(pane.openLink(unreachable))
    XCTAssertNotNil(pane.alertMessage)
    XCTAssertEqual(unreachable.kindDescription, String(localized: "Symbolic link"))
  }

  func testEditLinkTargetLivesInPropertiesOnlyAndCoversAliasesAndSymlinks() async throws {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    for section in CommandSection.allCases {
      XCTAssertFalse(
        registry.contextCommands(in: section).contains { $0.id == .editLinkTarget },
        "not in the context menu")
    }
    let folder = try harness.dir("Original")
    let alias = try FileOperations().createAlias(to: folder, in: harness.root)
    try link("sym", to: folder.path)
    try harness.file("plain.txt")
    let pane = await harness.pane()
    for (path, expected) in [
      (alias.path, true), (harness.root.appendingPathComponent("sym").path, true),
      (harness.root.appendingPathComponent("plain.txt").path, false),
    ] {
      pane.selection = [path]
      XCTAssertEqual(registry.isEnabled(.editLinkTarget, pane: pane), expected, path)
    }
  }

  func testAliasGetsANewOriginalUndoably() async throws {
    let first = try harness.dir("First")
    let second = try harness.dir("Second")
    let alias = try FileOperations().createAlias(to: first, in: harness.root)
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: alias.path))
    pane.commitAliasTarget(item, original: second)
    let moved = await waitUntil {
      pane.item(withID: alias.path)?.link?.targetURL?.lastPathComponent == "Second"
    }
    XCTAssertTrue(moved)
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "Edit Link"))"))
    await harness.undo.undo()
    let restored = await waitUntil {
      (try? DirectoryLoader.loadSync(self.harness.root, includeHidden: false))?
        .first { $0.id == alias.path }?.link?.targetURL?.lastPathComponent == "First"
    }
    XCTAssertTrue(restored)
  }

  func testPropertiesNameArchivesByFormatAndLinksByType() throws {
    let zip = FileItem(
      url: harness.root.appendingPathComponent("bundle.zip"), isDirectory: false,
      contentTypeIdentifier: "public.zip-archive")
    XCTAssertEqual(InfoPanelText.kind(of: zip), String(localized: "Archive (\("ZIP"))"))
    let tgz = FileItem(
      url: harness.root.appendingPathComponent("src.tar.gz"), isDirectory: false,
      contentTypeIdentifier: "org.gnu.gnu-zip-archive")
    XCTAssertEqual(InfoPanelText.kind(of: tgz), String(localized: "Archive (\("TAR.GZ"))"))

    let folderLink = FileItem(
      url: harness.root.appendingPathComponent("L"), isDirectory: false, isSymlink: true
    )
    .withLink(
      LinkInfo(
        kind: .symlink, rawTarget: "/x", targetURL: URL(fileURLWithPath: "/x"), target: .folder))
    XCTAssertTrue(InfoPanelText.kind(of: folderLink).hasSuffix(String(localized: "Symbolic link")))
    XCTAssertEqual(InfoPanelText.linkType(folderLink.link!), String(localized: "Symbolic link"))
    let alias = FileItem(url: harness.root.appendingPathComponent("A"), isDirectory: false)
      .withLink(
        LinkInfo(
          kind: .alias, rawTarget: "/x", targetURL: URL(fileURLWithPath: "/x"), target: .folder))
    XCTAssertEqual(InfoPanelText.linkType(alias.link!), String(localized: "Alias"))

    let archive = harness.root.appendingPathComponent("photos.zip")
    XCTAssertEqual(
      InfoPanelText.locationKind(of: ArchiveURL.root(of: archive)),
      String(localized: "\(InfoPanelText.archiveKind(name: "photos.zip")), read-only"))
    XCTAssertEqual(
      InfoPanelText.locationKind(
        of: ArchiveURL.child(
          of: ArchiveURL.Location(archiveFile: archive, innerPath: ""),
          innerPath: "2026")),
      String(localized: "Folder in “\("photos.zip")”, read-only"))
    XCTAssertNil(InfoPanelText.locationKind(of: harness.root), "plain folders need no extra line")
  }
}
