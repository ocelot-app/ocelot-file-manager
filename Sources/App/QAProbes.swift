#if DEBUG
  import AppKit
  import SwiftUI

  /// `-OcelotQAProbe rename|search-open|new-folder|tab-race` (with `-OcelotStartPath` and
  /// `-OcelotDebugClicks YES`): drives the start pane through the registry like
  /// the menus do and prints one `OcelotQA` line per step to stderr. Only for
  /// fixture folders: it renames nothing and never opens files in other apps;
  /// `new-folder` makes two folders there (English menu titles only).
  @MainActor
  enum QAProbes {
    /// Long enough for the first window and its first listing to land.
    private static let startDelay: Duration = .seconds(3)
    /// SwiftUI and AppKit settle (field editors, tabs, windows) within this.
    private static let settle: Duration = .seconds(1)

    static func arm(registry: CommandRegistry, panes: PaneRegistry) {
      guard let scenario = DebugProbes.string("OcelotQAProbe"), let start = DebugProbes.startPath
      else { return }
      Task {
        try? await Task.sleep(for: startDelay)
        guard
          let pane = panes.livePanes.first(where: { $0.currentURL == start.standardizedFileURL })
        else {
          log("no pane at \(start.path)")
          return
        }
        switch scenario {
        case "rename": await rename(pane, registry: registry)
        case "search-open": await searchOpen(pane, registry: registry, panes: panes)
        case "new-folder": await newFolder(pane, registry: registry)
        case "tab-race": await tabRace(pane)
        default: log("unknown scenario \(scenario)")
        }
        log("done")
      }
    }

    // MARK: Rename never sticks without a field

    private static func rename(_ pane: PaneModel, registry: CommandRegistry) async {
      guard let file = pane.items.first(where: { !$0.isDirectory }),
        let folder = pane.items.first(where: \.isDirectory)
      else {
        log("fixture needs a file and a folder")
        return
      }
      pane.selection = [file.id]
      await step("list: Rename", pane, registry) { registry.perform(.rename, pane: pane) }
      await step("list → gallery while renaming", pane, registry) { pane.setViewMode(.gallery) }
      pane.selection = [file.id]
      await step("gallery: Rename", pane, registry) { registry.perform(.rename, pane: pane) }
      await step("gallery: F2 path (beginRename)", pane, registry) { pane.beginRename() }
      await step("gallery → grid", pane, registry) { pane.setViewMode(.gridMedium) }
      pane.selection = [file.id]
      await step("grid: Rename", pane, registry) { registry.perform(.rename, pane: pane) }
      await step("grid: navigate into folder while renaming", pane, registry) {
        pane.navigate(to: folder.url)
      }
      await step("back", pane, registry) { pane.goBack() }
      pane.setViewMode(.list)
      pane.selection = [file.id]
      await step("list: slow click armed, then ⌘5", pane, registry) {
        pane.armSlowClickRename(of: file)
        pane.setViewMode(.gallery)
      }
      try? await Task.sleep(for: .seconds(InputState.doubleClickInterval))
      await step("after the double-click interval", pane, registry) {}
      await pane.reloadAndWait()
      log("file still named \(file.name): \(pane.items.contains { $0.id == file.id })")
    }

    private static func step(
      _ label: String, _ pane: PaneModel, _ registry: CommandRegistry,
      _ action: () -> Void
    ) async {
      action()
      try? await Task.sleep(for: settle)
      let responder = NSApp.windows.compactMap(\.firstResponder).map { responder in
        let name = String(describing: type(of: responder))
        guard let editor = responder as? NSTextView, editor.isFieldEditor else { return name }
        return "\(name)(\"\(editor.string)\")"
      }
      log(
        "\(label): mode=\(pane.viewMode.rawValue) renaming=\(pane.renamingID.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "-") "
          + "editingText=\(pane.isEditingText) renameEnabled=\(registry.isEnabled(.rename, pane: pane)) "
          + "deleteEnabled=\(registry.isEnabled(.moveToTrash, pane: pane)) responders=\(responder)")
    }

    // MARK: New Folder starts its rename

    private static func newFolder(_ pane: PaneModel, registry: CommandRegistry) async {
      await step("command: New Folder", pane, registry) { registry.perform(.newFolder, pane: pane) }
      pane.cancelRename()
      let menu = NSHostingMenu(
        rootView: BackgroundContextMenu(model: pane).environment(registry))
      menu.update()
      log("background menu items: \(menu.items.map(\.title))")
      await step("context menu: New Folder", pane, registry) {
        if let index = menu.items.firstIndex(where: { $0.title == "New Folder" }) {
          menu.performActionForItem(at: index)
        }
      }
    }

    // MARK: A quick switch back after opening a tab keeps the old tab's folder

    private static func tabRace(_ pane: PaneModel) async {
      guard let window = pane.window,
        let folder = pane.items.first(where: \.isDirectory)
      else {
        log("fixture needs a folder")
        return
      }
      let home = window.activeTab
      let start = pane.currentURL
      for delay in [-1, 0, 1, 5, 16, 50, 150] {
        let tab = window.newTab(startingAt: folder.url)
        if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
        if delay == 0 { await Task.yield() }
        window.activate(home.id)
        try? await Task.sleep(for: settle)
        log(
          "delay \(delay) ms: first tab at \(pane.currentURL.lastPathComponent) "
            + "(\(pane.currentURL == start ? "kept" : "MOVED"))")
        if pane.currentURL != start { pane.navigate(to: start) }
        window.close(tab)
        try? await Task.sleep(for: settle)
      }
      // A search typed in one tab must not follow into the other.
      let tab = window.newTab(startingAt: folder.url)
      try? await Task.sleep(for: settle)
      tab.activePane.searchText = "zz"
      try? await Task.sleep(for: settle)
      window.activate(home.id)
      try? await Task.sleep(for: settle)
      log("search: first tab \"\(pane.searchText)\", second \"\(tab.activePane.searchText)\"")
      window.close(tab)
    }

    // MARK: Open in New Tab / Window from search results

    private static func searchOpen(
      _ pane: PaneModel, registry: CommandRegistry, panes: PaneRegistry
    ) async {
      pane.searchText = DebugProbes.string("OcelotSearchText") ?? "hit"
      for _ in 0..<50 where pane.isSearchRunning || pane.searchResults.isEmpty {
        try? await Task.sleep(for: .milliseconds(100))
      }
      try? await Task.sleep(for: settle)
      pane.selectAll()
      log(
        "results=\(names(pane.items)) newTab=\(registry.isEnabled(.openInNewTab, pane: pane)) "
          + "newWindow=\(registry.isEnabled(.openInNewWindow, pane: pane))")
      let windowsBefore = visibleWindowCount
      registry.perform(.openInNewTab, pane: pane)
      try? await Task.sleep(for: .seconds(2))
      for tab in pane.window?.tabs ?? [] {
        let tabPane = tab.activePane
        log(
          "tab \(tabPane.currentURL.path) searching=\(tabPane.showsSearchResults) selected=\(names(tabPane.selectedItems))"
        )
      }
      let lastResult: Set<FileItem.ID> = pane.items.last.map { [$0.id] } ?? []
      pane.selection = lastResult
      registry.perform(.openInNewWindow, pane: pane)
      try? await Task.sleep(for: .seconds(3))
      log("windows \(windowsBefore) → \(visibleWindowCount)")
      for other in panes.livePanes where other.window !== pane.window {
        log("new window pane \(other.currentURL.path) selected=\(names(other.selectedItems))")
      }
      pane.searchText = ""
      try? await Task.sleep(for: settle)
      pane.selection = []
      log(
        "plain listing, nothing selected: newTab=\(registry.isEnabled(.openInNewTab, pane: pane))")
    }

    private static var visibleWindowCount: Int {
      NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.count
    }

    private static func names(_ items: [FileItem]) -> [String] { items.map(\.name) }

    private static func log(_ text: String) {
      FileHandle.standardError.write(Data("OcelotQA \(text)\n".utf8))
    }
  }
#endif
