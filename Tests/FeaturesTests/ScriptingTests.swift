import AppKit
import XCTest

/// AppleScript, headless: the dictionary is well formed, uses the system
/// file manager's codes and names classes and keys that exist; the wrappers
/// drive a real WindowState the way a script would, and bad input becomes a
/// script error, never a crash.
@MainActor
final class ScriptingTests: XCTestCase {
  var harness: PaneHarness!
  var session: SessionCoordinator!
  var window: WindowState!
  var opener: WindowOpener!

  override func setUpWithError() throws {
    harness = try PaneHarness()
    session = SessionCoordinator(persistence: try harness.makePersistence())
    window = WindowState(startURL: harness.root) { [harness] url in harness!.makePane(at: url) }
    session.register(window)
    opener = WindowOpener()
    ScriptingContext.install(session: session, opener: opener)
  }

  override func tearDown() {
    for tab in window.tabs { tab.retire() }
    harness.tearDown()
  }

  private var root: URL { harness.root.standardizedFileURL }

  // MARK: The dictionary

  private var sdef: XMLDocument {
    get throws {
      let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Ocelot.sdef")
      return try XMLDocument(contentsOf: url, options: [])
    }
  }

  private func strings(_ xpath: String) throws -> [String] {
    try sdef.nodes(forXPath: xpath).compactMap(\.stringValue)
  }

  func testTheDictionaryNamesClassesAndKeysThatExist() throws {
    for name in try strings("//cocoa/@class") where !name.hasPrefix("NS") {
      XCTAssertNotNil(NSClassFromString(name), "\(name) is missing")
    }
    let keyed: [(sdefClass: String, type: AnyClass)] = [
      ("window", ScriptableWindow.self), ("tab", ScriptableTab.self),
      ("container", ScriptableContainer.self), ("file", ScriptableFile.self),
      ("application", OpenRequestDelegate.self),
    ]
    for entry in keyed {
      let base = "//class[@name='\(entry.sdefClass)']"
      for key in try strings("\(base)/*/cocoa/@key") where key != "isActive" {
        XCTAssertTrue(
          entry.type.instancesRespond(to: NSSelectorFromString(key)), "\(entry.type) has no \(key)")
      }
      for name in try strings("\(base)/property[not(cocoa)]/@name")
      where entry.sdefClass != "application" {
        XCTAssertTrue(
          entry.type.instancesRespond(to: NSSelectorFromString(name)),
          "\(entry.type) has no \(name)")
      }
      for method in try strings("\(base)/responds-to/cocoa/@method")
      where entry.sdefClass != "application" {
        XCTAssertTrue(
          entry.type.instancesRespond(to: NSSelectorFromString(method)),
          "\(entry.type) has no \(method)")
      }
    }
    for key in ["target", "scriptSelection"] {
      let setter = NSSelectorFromString("set\(key.prefix(1).uppercased())\(key.dropFirst()):")
      let owner: AnyClass = key == "target" ? ScriptableWindow.self : OpenRequestDelegate.self
      XCTAssertTrue(owner.instancesRespond(to: setter), "\(key) is settable")
    }
  }

  /// A script written for the system's file manager compiles to the same events.
  func testTermsUseTheSystemFileManagersCodes() throws {
    let expected = [
      "Finder window": "brow", "window": "cwin", "container": "ctnr", "folder": "cfol",
      "disk": "cdis", "file": "file", "alias list": "alst",
    ]
    for (name, code) in expected {
      XCTAssertEqual(try strings("//class[@name='\(name)']/@code"), [code], name)
    }
    let properties = [
      "target": "fvtg", "current view": "pvew", "selection": "sele", "home": "home",
      "insertion location": "pins", "startup disk": "sdsk", "name extension": "nmxt",
      "kind": "kind", "size": "ptsz", "creation date": "ascd", "modification date": "asmo",
      "container": "ctnr", "URL": "pURL",
    ]
    for (name, code) in properties {
      XCTAssertEqual(Set(try strings("//property[@name='\(name)']/@code")), [code], name)
    }
    let commands = [
      "reveal": "miscmvis", "select": "miscslct", "open": "aevtodoc", "activate": "miscactv",
      "make": "corecrel", "exists": "coredoex", "count": "corecnte",
    ]
    for (name, code) in commands {
      XCTAssertEqual(try strings("//command[@name='\(name)']/@code"), [code], name)
    }
    XCTAssertEqual(
      Set(try strings("//enumeration[@name='ecvw']/enumerator/@code")),
      ["icnv", "lsvw", "clvw", "flvw"])
  }

  func testNoCommandChangesFiles() throws {
    let verbs = Set(try strings("//command/@name"))
    XCTAssertTrue(verbs.isDisjoint(with: ["delete", "move", "duplicate", "set name", "empty"]))
    XCTAssertEqual(try strings("//command[@name='make']/parameter/@name"), ["new", "to"])
  }

  /// Placed after a class, the extension of "item" breaks that class's terms
  /// for the script compiler, so it comes first.
  func testTheItemExtensionComesFirst() throws {
    let first = try sdef.nodes(forXPath: "/dictionary/suite[1]/*[1]").first as? XMLElement
    XCTAssertEqual(first?.name, "class-extension")
    XCTAssertEqual(first?.attribute(forName: "extends")?.stringValue, "item")
  }

  // MARK: Items

  func testItemsAreFoldersFilesAndDisks() async throws {
    let docs = try harness.dir("Docs")
    let file = try harness.file("odd:name.txt", bytes: 12)
    let app = try harness.dir("Tool.app")
    let pane = await harness.pane(at: root)
    let byName = Dictionary(uniqueKeysWithValues: pane.items.map { ($0.name, $0) })

    let folder = ScriptableItem.make(try XCTUnwrap(byName["Docs"]))
    XCTAssertTrue(folder is ScriptableFolder)
    XCTAssertEqual(
      folder.urlText, URL(fileURLWithPath: docs.path, isDirectory: true).absoluteString)
    XCTAssertNil(folder.size, "a folder's size is not measured for a script")

    let scripted = ScriptableItem.make(try XCTUnwrap(byName["odd:name.txt"]))
    XCTAssertTrue(scripted is ScriptableFile)
    XCTAssertEqual(scripted.name, "odd/name.txt", "a colon on disk is a slash in a script")
    XCTAssertEqual(scripted.nameExtension, "txt")
    XCTAssertEqual(scripted.size, 12)
    XCTAssertEqual(scripted.parentContainer?.url.path, file.deletingLastPathComponent().path)

    XCTAssertTrue(ScriptableItem.make(try XCTUnwrap(byName["Tool.app"])) is ScriptableFile)
    XCTAssertEqual(app.pathExtension, "app")
    XCTAssertTrue(ScriptableItem.folder(StandardLocations.root) is ScriptableDisk)
    XCTAssertNil(ScriptableItem.folder(StandardLocations.root).parentContainer)
  }

  func testNamesThatWouldLeaveTheFolderNameNothing() {
    XCTAssertNil(ScriptName.posixComponent(fromScripted: ".."))
    XCTAssertNil(ScriptName.posixComponent(fromScripted: "."))
    XCTAssertNil(ScriptName.posixComponent(fromScripted: ""))
    XCTAssertEqual(ScriptName.posixComponent(fromScripted: "a/b"), "a:b")
    let container = ScriptableItem.folder(root)
    XCTAssertNil(container.item(named: ".."))
  }

  func testElementsComeFromTheLoadedPaneAndNamesFromTheDisk() async throws {
    try harness.file("a.txt")
    try harness.dir("Sub")
    await window.activePane.reloadAndWait()
    window.activePane.watcher?.cancel()
    let late = try harness.file("late.txt")  // on disk, not yet in the pane's listing
    let container = ScriptableItem.folder(root)
    XCTAssertEqual(Set(container.scriptItems.map(\.name)), ["a.txt", "Sub"])
    XCTAssertEqual(container.scriptFolders.map(\.name), ["Sub"])
    XCTAssertEqual(container.scriptFiles.map(\.name), ["a.txt"])
    XCTAssertNotNil(container.item(named: late.lastPathComponent), "a script asks if it exists")
    try FileManager.default.removeItem(at: late)
    XCTAssertNil(container.item(named: late.lastPathComponent))
    XCTAssertNotNil(container.file(named: "a.txt"))
    XCTAssertNil(container.folder(named: "a.txt"))
  }

  /// A tab in the background does not follow its folder: its old listing
  /// must not tell a script that a file is not there.
  func testABackgroundTabsListingIsNotUsed() async throws {
    try harness.file("a.txt")
    let pane = window.activePane
    await pane.reloadAndWait()
    window.newTab(startingAt: try harness.dir("Other"))
    XCTAssertFalse(pane.isLive)
    try harness.file("late.txt")
    let names = ScriptableItem.folder(root).scriptItems.map(\.name)
    XCTAssertEqual(Set(names), ["a.txt", "late.txt", "Other"])
    XCTAssertNotNil(ScriptableItem.folder(root).file(named: "late.txt"))
  }

  /// Between a change and the listing that shows it the disk is asked.
  func testAListingWithAChangeOnItsWayIsNotUsed() async throws {
    let pane = window.activePane
    await pane.reloadAndWait()
    XCTAssertNotNil(ScriptingContext.loadedPane(showing: root))
    pane.pacer.changed {}
    XCTAssertNil(ScriptingContext.loadedPane(showing: root))
  }

  func testAFolderNoPaneShowsIsReadFromDisk() throws {
    let sub = try harness.dir("Unshown")
    try harness.file("b.txt", in: sub)
    try harness.file("a.txt", in: sub)
    try harness.file(".hidden", in: sub)
    try harness.dir("Inner.app", in: sub)
    let container = ScriptableItem.folder(sub)
    XCTAssertEqual(container.scriptItems.map(\.name), ["a.txt", "b.txt", "Inner.app"])
    XCTAssertNotNil(container.folder(named: "Inner.app"), "a path may go through a package")
    XCTAssertNil(container.file(named: "missing.txt"))
    XCTAssertEqual(container.item(named: "a.txt")?.kind?.isEmpty, false)
  }

  func testAListingOverTheCapIsRefusedNotCut() throws {
    let big = try harness.dir("Big")
    for index in 0..<3 { try harness.file("f\(index)", in: big) }
    XCTAssertThrowsError(try ScriptFileSystem.listing(of: big, limit: 2)) { error in
      XCTAssertEqual(ScriptingContext.Failure.from(error).number, -1_703)
    }
    XCTAssertEqual(try ScriptFileSystem.listing(of: big, limit: 3).count, 3)
  }

  /// References are built from the startup disk down, each level under the
  /// key its class is listed by. (AppKit makes the specifiers only where the
  /// dictionary is loaded: the app, not this test bundle.)
  func testReferencesAreBuiltFromTheStartupDiskDown() {
    let file = ScriptableItem.make(
      FileItem(url: URL(fileURLWithPath: "/Users/me/a.txt"), name: "a.txt", isDirectory: false))
    XCTAssertEqual(file.elementKey, "scriptFiles")
    let parent = file.parentContainer
    XCTAssertEqual(parent?.elementKey, "scriptFolders")
    XCTAssertEqual(parent?.name, "me")
    XCTAssertEqual(parent?.parentContainer?.parentContainer?.url.path, "/")
    XCTAssertTrue(parent?.parentContainer?.parentContainer is ScriptableDisk)
  }

  // MARK: Windows

  func testTheTargetIsTheActivePanesFolderAndCanBeSet() async throws {
    let photos = try harness.dir("Photos")
    let file = try harness.file("a.txt")
    let scripted = try XCTUnwrap(ScriptingContext.windows.first.map(ScriptableWindow.make))
    XCTAssertTrue(scripted is ScriptableFinderWindow)
    XCTAssertEqual(scripted.target?.url, root)

    scripted.setTarget(NSAppleEventDescriptor(fileURL: photos))
    XCTAssertEqual(window.activePane.currentURL, photos.standardizedFileURL)
    scripted.setTarget(ScriptableItem.folder(harness.root))
    XCTAssertEqual(window.activePane.currentURL, root)
    scripted.setTarget(NSAppleEventDescriptor(fileURL: file))
    XCTAssertEqual(window.activePane.currentURL, root, "a file is not a target")
    scripted.setTarget(NSAppleEventDescriptor(string: "relative/path"))
    XCTAssertEqual(window.activePane.currentURL, root, "text must be a POSIX path")
  }

  func testTheCurrentViewUsesTheSystemsViews() async throws {
    let scripted = ScriptableWindow.make(window)
    XCTAssertEqual(scripted.currentView, ScriptView.listView)
    scripted.currentView = ScriptView.flowView
    XCTAssertEqual(window.activePane.viewMode, .gallery)
    scripted.currentView = ScriptView.iconView
    XCTAssertEqual(window.activePane.viewMode, .gridMedium)
    XCTAssertEqual(scripted.currentView, ScriptView.iconView)
    scripted.currentView = ScriptView.columnView
    XCTAssertEqual(window.activePane.viewMode, .list, "no column view: the list")
    scripted.currentView = FourCharCode(code: "Nope")
    XCTAssertEqual(window.activePane.viewMode, .list, "an unknown code changes nothing")
  }

  func testTabsHaveTargetsAndCloseLikeCommandW() throws {
    let photos = try harness.dir("Photos")
    window.newTab(startingAt: photos)
    let scripted = ScriptableWindow.make(window)
    XCTAssertEqual(scripted.scriptTabs.map { $0.target?.url }, [root, photos.standardizedFileURL])
    let tab = try XCTUnwrap(scripted.tab(withUniqueID: window.activeTab.id.uuidString))
    _ = tab.handleCloseScriptCommand(NSCloseCommand())
    XCTAssertEqual(window.tabs.count, 1)
    var closedWindow = false
    window.closeHostWindow = { closedWindow = true }
    _ = try XCTUnwrap(scripted.scriptTabs.first).handleCloseScriptCommand(NSCloseCommand())
    XCTAssertTrue(closedWindow, "the last tab closes its window")
  }

  /// A reference is built from the containers up; wrappers are made per
  /// access, so a tab keeps its window alive.
  func testATabKeepsTheWindowItsReferenceIsBuiltFrom() throws {
    weak var weakWindow: ScriptableWindow?
    let tab: ScriptableTab = {
      let scripted = ScriptableWindow.make(window)
      weakWindow = scripted
      return scripted.scriptTabs[0]
    }()
    XCTAssertNotNil(weakWindow)
    XCTAssertTrue(tab.window === weakWindow)
  }

  func testANewWindowIsAnsweredOnceItRegisters() async throws {
    let photos = try harness.dir("Photos")
    var opened: WindowState?
    opener.openRequest = { [harness, session] request in
      let made = WindowState(id: request.token, startURL: request.folder) { url in
        harness!.makePane(at: url)
      }
      opened = made
      Task { @MainActor in session!.register(made) }
    }
    let made = try await ScriptingContext.makeWindow(at: photos)
    XCTAssertTrue(made === opened)
    XCTAssertEqual(made.activePane.currentURL, photos.standardizedFileURL)
    for tab in made.tabs { tab.retire() }
  }

  func testAWindowThatNeverOpensIsAScriptError() async throws {
    ScriptingContext.windowOpenTimeout = .milliseconds(50)
    defer { ScriptingContext.windowOpenTimeout = .seconds(5) }
    opener.openRequest = { _ in }
    do {
      _ = try await ScriptingContext.makeWindow(at: root)
      XCTFail("nothing opened")
    } catch {
      XCTAssertEqual(ScriptingContext.Failure.from(error).number, -10_000)
    }
  }

  // MARK: Selection and commands

  func testSelectionIsReadAndWrittenWithItemsOfTheFrontWindow() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    await window.activePane.reloadAndWait()
    try ScriptingContext.select([a.standardizedFileURL, b.standardizedFileURL])
    XCTAssertEqual(
      Set(ScriptingContext.selection.map(\.url)), [a, b].map(\.standardizedFileURL).asSet)

    let elsewhere = try harness.file("c.txt", in: try harness.dir("Other"))
    XCTAssertThrowsError(try ScriptingContext.select([elsewhere.standardizedFileURL])) { error in
      XCTAssertEqual((error as? ScriptingContext.Failure)?.number, -1_728)
    }
    XCTAssertEqual(window.activePane.selection.count, 2, "a refused select changes nothing")
  }

  func testScriptValuesBecomeFilesOnDiskOrAScriptError() throws {
    let file = try harness.file("a.txt")
    let list = NSAppleEventDescriptor.list()
    list.insert(NSAppleEventDescriptor(fileURL: file), at: 1)
    list.insert(NSAppleEventDescriptor(string: file.path), at: 2)
    XCTAssertEqual(try ScriptValue.fileURLs(list), [file, file].map(\.standardizedFileURL))
    XCTAssertEqual(try ScriptValue.fileURLs([[file]] as [Any]), [file.standardizedFileURL])
    XCTAssertEqual(try ScriptValue.fileURLs(ScriptableItem.folder(root)), [root])
    XCTAssertEqual(try ScriptValue.fileURLs(nil), [])

    let refused: [Any] = [
      NSAppleEventDescriptor(string: "relative.txt"), NSAppleEventDescriptor(int32: 7),
      URL(string: "https://example.com/a") as Any, 42,
      Array(repeating: file, count: ScriptingContext.maxItems + 1),
    ]
    for value in refused {
      XCTAssertThrowsError(try ScriptValue.fileURLs(value)) { error in
        XCTAssertEqual((error as? ScriptingContext.Failure)?.number, -1_703, "\(value)")
      }
    }
  }

  func testItemsCoerceToAliasesAndColonPaths() throws {
    let folder = ScriptableItem.folder(URL(fileURLWithPath: "/Users/me"))
    let alias = try XCTUnwrap(ScriptValue.coerced([folder], to: typeAlias, single: true))
    XCTAssertEqual(alias.descriptorType, typeFileURL, "AppleScript makes the alias")
    XCTAssertEqual(alias.fileURLValue?.path, "/Users/me")
    let list = try XCTUnwrap(
      ScriptValue.coerced([folder, folder], to: ScriptValue.aliasList, single: false))
    XCTAssertEqual(list.numberOfItems, 2)
    let text = try XCTUnwrap(ScriptValue.coerced([folder], to: typeUnicodeText, single: true))
    XCTAssertEqual(text.stringValue, "\(ScriptFileSystem.startupDiskName):Users:me:")
    XCTAssertNil(ScriptValue.coerced([folder], to: typeSInt32, single: true), "AppKit's to answer")
  }

  func testRevealOpensATabWithTheItemsAndRefusesWhatDoesNotExist() async throws {
    opener.openRequest = { _ in }
    let folder = try harness.dir("Docs")
    let file = try harness.file("report.txt", in: folder)
    do {
      try await ScriptingContext.reveal([harness.root.appendingPathComponent("missing.txt")])
      XCTFail("a missing item is a script error")
    } catch {
      XCTAssertEqual((error as? ScriptingContext.Failure)?.number, -1_728)
    }
    XCTAssertEqual(window.tabs.count, 1, "nothing opened")
    try await ScriptingContext.reveal([file])
    let shown = await waitUntil {
      self.window.activePane.selection == [file.standardizedFileURL.path]
    }
    XCTAssertTrue(shown)
    XCTAssertEqual(window.activePane.currentURL, folder.standardizedFileURL)
  }

  func testOpenShowsFoldersAsTabs() async throws {
    let folder = try harness.dir("Docs")
    try ScriptingContext.open([folder.standardizedFileURL])
    let opened = await waitUntil { self.window.tabs.count == 2 }
    XCTAssertTrue(opened)
    XCTAssertEqual(window.activePane.currentURL, folder.standardizedFileURL)
  }

  func testTheInsertionLocationIsTheFrontFolder() {
    XCTAssertEqual(ScriptingContext.insertionLocation.url, root)
  }
}

extension Array where Element: Hashable {
  fileprivate var asSet: Set<Element> { Set(self) }
}
