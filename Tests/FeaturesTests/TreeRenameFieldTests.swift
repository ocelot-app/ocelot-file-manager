import AppKit
import SwiftUI
import XCTest

/// The name field in a row of the sidebar tree, in a real list off screen:
/// what is typed is saved only when the user ends it, never because the tree
/// was drawn again or the row went away.
@MainActor
final class TreeRenameFieldTests: XCTestCase {
  private var harness: PaneHarness!
  private var window: NSWindow?
  private var pane: PaneModel!
  private var sidebar: SidebarModel!
  private var state: WindowState!
  private var root: TreeNode!
  private var place: URL!
  private var folder: URL!
  private let size = NSSize(width: 260, height: 300)

  private struct TreeList: View {
    let root: TreeNode
    let pane: PaneModel
    let sidebar: SidebarModel
    @State private var selection: String?

    var body: some View {
      List(selection: $selection) {
        TreeRowView(node: root, pane: pane, sidebar: sidebar, symbol: "house")
      }
      .listStyle(.sidebar)
    }
  }

  override func setUp() async throws {
    harness = try PaneHarness()
    let shown = try harness.dir("shown")
    place = try harness.dir("place")
    folder = try harness.dir("Work", in: place)
    state = WindowState(startURL: shown) { [harness] url in harness!.makePane(at: url) }
    sidebar = SidebarModel(registry: harness.providers, favorites: FavoritesStore(paths: []))
    state.sidebar = sidebar
    pane = state.activePane
    await pane.reloadAndWait()
    root = TreeNode(
      url: place, loader: TreeLoader(registry: harness.providers),
      pool: TreeWatcherPool(capacity: 8))
    root.isExpanded = true
    _ = await root.loadedChildren()
    let list = TreeList(root: root, pane: pane, sidebar: sidebar)
      .defaultAppStorage(harness.settings)
      .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: list), size: size, styleMask: [.titled])
  }

  override func tearDown() async throws {
    window?.close()
    window = nil
    root.isExpanded = false
    state.retire()
    harness.tearDown()
  }

  // MARK: Helpers

  private var editor: NSTextView? {
    guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else {
      return nil
    }
    return editor
  }

  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: place.path).sorted()
  }

  private func expect(
    file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool
  ) async {
    let met = await waitUntil { condition() }
    XCTAssertTrue(met, "the expected state never came", file: file, line: line)
  }

  /// Opens the field on Work and types `text` over the name.
  private func type(_ text: String) async throws -> NSTextView {
    let node = try XCTUnwrap(root.children?.first { $0.name == "Work" })
    sidebar.beginRename(sidebar.subject(for: node, in: root.id, role: .item), pane: pane)
    await expect { self.editor?.string == "Work" }
    try await Task.sleep(for: Timing.selectStemDelay * 3)  // the field selects its name last
    let editor = try XCTUnwrap(editor)
    editor.insertText(text, replacementRange: NSRange(location: 0, length: 4))
    XCTAssertEqual(editor.string, text)
    return editor
  }

  // MARK: Tests

  func testReturnSavesAndThePaneDoesNotMove() async throws {
    let before = pane.currentURL
    let editor = try await type("Projects")
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    await expect { (try? self.names()) == ["Projects"] }
    XCTAssertNil(sidebar.renaming)
    XCTAssertEqual(pane.currentURL, before)
  }

  func testEscapeChangesNothing() async throws {
    let editor = try await type("Projects")
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    await expect { self.sidebar.renaming == nil }
    try await Task.sleep(for: .milliseconds(150))  // proving nothing is saved late
    XCTAssertEqual(try names(), ["Work"])
  }

  func testLosingTheKeyboardSaves() async throws {
    _ = try await type("Projects")
    window?.makeFirstResponder(nil)
    await expect { (try? self.names()) == ["Projects"] }
  }

  /// Another app adds a folder: the tree lists again around the open field.
  func testAReloadNeitherEndsNorSavesTheName() async throws {
    _ = try await type("Half")
    try harness.dir("Added", in: place)
    root.relist([place.standardizedFileURL.path])
    await expect { self.root.children?.count == 2 }
    try await Task.sleep(for: .milliseconds(200))  // the list draws the new row
    XCTAssertEqual(try names(), ["Added", "Work"])
    XCTAssertEqual(sidebar.renaming?.item.name, "Work")
    XCTAssertEqual(editor?.string, "Half", "the field still holds the keyboard and the text")
  }

  /// Home and the startup disk both reach a folder: it has a row under each.
  func testOnlyTheRowThatWasAskedShowsTheField() async throws {
    let above = TreeNode(
      url: harness.root, loader: TreeLoader(registry: harness.providers),
      pool: TreeWatcherPool(capacity: 8))
    above.isExpanded = true
    let places = await above.loadedChildren()
    let parent = try XCTUnwrap(places.first { $0.name == "place" })
    parent.isExpanded = true
    let folders = await parent.loadedChildren()
    let twin = try XCTUnwrap(folders.first { $0.name == "Work" })
    defer { above.isExpanded = false }
    let node = try XCTUnwrap(root.children?.first { $0.name == "Work" })
    XCTAssertEqual(node.id, twin.id, "one folder in two rows")
    window?.contentView = nil  // its list draws the same rows, the field too
    window?.close()
    let list = List {
      TreeRowView(node: root, pane: pane, sidebar: sidebar, symbol: "house")
      TreeRowView(node: above, pane: pane, sidebar: sidebar, symbol: "internaldrive")
    }
    .defaultAppStorage(harness.settings)
    .frame(width: size.width, height: size.height)
    window = hostOffScreen(NSHostingView(rootView: list), size: size, styleMask: [.titled])

    for (row, tree) in [(node, root.id), (twin, above.id)] {
      sidebar.beginRename(sidebar.subject(for: row, in: tree, role: .item), pane: pane)
      await expect { self.editor?.string == "Work" }
      try await Task.sleep(for: .milliseconds(150))  // proving no second field comes
      XCTAssertEqual(fields(in: window?.contentView).count, 1, "in the branch of \(tree)")
      sidebar.endRename()
      await expect { self.fields(in: self.window?.contentView).isEmpty }
    }
  }

  private func fields(in view: NSView?) -> [NSTextField] {
    guard let view else { return [] }
    let own = (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []
    return own + view.subviews.flatMap { fields(in: $0) }
  }

  func testAFoldedParentCancelsTheRename() async throws {
    _ = try await type("Half")
    root.setExpanded(false)
    await expect { self.sidebar.renaming == nil }
    try await Task.sleep(for: .milliseconds(150))  // proving nothing is saved late
    XCTAssertEqual(try names(), ["Work"])
  }

  func testAVanishedFolderIsNotRenamedAndNothingElseIs() async throws {
    _ = try await type("Half")
    try FileManager.default.removeItem(at: folder)
    try harness.dir("Other", in: place)
    root.relist([place.standardizedFileURL.path])
    await expect { self.sidebar.renaming == nil }
    XCTAssertEqual(try names(), ["Other"])
  }
}
