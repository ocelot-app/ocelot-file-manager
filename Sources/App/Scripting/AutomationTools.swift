import Foundation

/// The MCP tools, on the app's side: the same windows, panes and commands
/// AppleScript reaches (ScriptingContext), answered as JSON. What an answer
/// may hold: paths, names, kinds, sizes and dates of items, the folders
/// windows show — never what is inside a file. Lists are capped
/// (AutomationLimits) and say how long they really were.
@MainActor
enum AutomationTools {
  static func perform(_ request: AutomationRequest) async -> AutomationEvent.Reply {
    do {
      return .success(try await result(of: request))
    } catch {
      return .failure(ScriptingContext.Failure.from(error).message)
    }
  }

  private static func result(of request: AutomationRequest) async throws -> JSONValue {
    switch request {
    case .getSelection: return try selection()
    case .getFrontWindow: return describe(try frontWindow(), detailed: true)
    case .listWindows: return windows()
    case .openFolder(let path): return try await openFolder(path)
    case .navigate(let path): return try await navigate(path)
    case .activateTab(let number): return try activateTab(number)
    case .closeTab(let number): return try closeTab(number)
    case .reveal(let paths):
      try await ScriptingContext.reveal(paths.map(url(fromPath:)))
      return .object(["revealed": .number(Double(paths.count))])
    case .select(let paths):
      try ScriptingContext.select(paths.map(url(fromPath:)))
      return .object(["selected": .number(Double(paths.count))])
    }
  }

  // MARK: Reading

  private static func selection() throws -> JSONValue {
    let pane = try frontWindow().activePane
    let selected = pane.selectedItems
    return .object([
      "folder": describe(folderOf: pane),
      "count": .number(Double(selected.count)),
      "truncated": .bool(selected.count > AutomationLimits.maxListedItems),
      "items": .array(selected.prefix(AutomationLimits.maxListedItems).map(describe)),
    ])
  }

  private static func windows() -> JSONValue {
    let all = ScriptingContext.windows
    let listed = all.prefix(AutomationLimits.maxListedWindows).map { describe($0, detailed: false) }
    return .object([
      "count": .number(Double(all.count)), "truncated": .bool(all.count > listed.count),
      "windows": .array(listed),
    ])
  }

  private static func frontWindow() throws -> WindowState {
    guard let window = ScriptingContext.windows.first else {
      throw ScriptingContext.Failure.nothingToActOn(String(localized: "No Ocelot window is open."))
    }
    return window
  }

  private static func describe(_ window: WindowState, detailed: Bool) -> JSONValue {
    let pane = window.activePane
    var fields: [String: JSONValue] = [
      "folder": describe(folderOf: pane),
      "view": .string(ScriptView.name(for: pane.viewMode)),
      "tabCount": .number(Double(window.tabs.count)),
    ]
    guard detailed else { return .object(fields) }
    fields["selectionCount"] = .number(Double(pane.selection.count))
    fields["tabs"] = .array(
      window.tabs.prefix(AutomationLimits.maxListedTabs).enumerated().map { position, tab in
        .object([
          "number": .number(Double(position + 1)),
          "folder": describe(folderOf: tab.activePane),
          "active": .bool(tab.id == window.activeTab.id),
        ])
      })
    return .object(fields)
  }

  /// A folder by its path; a server, an archive or a list (Recents) by its title.
  private static func describe(folderOf pane: PaneModel) -> JSONValue {
    var fields: [String: JSONValue] = ["name": .string(pane.title)]
    if pane.currentURL.isFileURL && !pane.isPlaceView {
      fields["path"] = .string(pane.currentURL.path)
    }
    return .object(fields)
  }

  private static func describe(_ item: FileItem) -> JSONValue {
    var fields: [String: JSONValue] = [
      "name": .string(item.name), "kind": .string(item.kindDescription),
      "isFolder": .bool(item.sortsAsFolder),
    ]
    if item.url.isFileURL {
      fields["path"] = .string(item.url.path)
    } else {
      fields["location"] = .string(item.url.absoluteString)
    }
    if !item.sortsAsFolder, let size = item.size { fields["size"] = .number(Double(size)) }
    if let modified = item.modified { fields["modified"] = .string(modified.formatted(.iso8601)) }
    return .object(fields)
  }

  // MARK: Acting

  /// A new tab at the folder, made before the answer so the tab list it
  /// carries is already true; with no window open, a new window.
  private static func openFolder(_ path: String) async throws -> JSONValue {
    let folder = try await openableFolder(path)
    guard let window = ScriptingContext.windows.first else {
      try ScriptingContext.open([folder])
      return .object(["opened": .string(folder.path)])
    }
    window.newTab(startingAt: folder)
    WindowService.activateApp()
    return .object(["opened": .string(folder.path), "window": describe(window, detailed: true)])
  }

  /// The folder in the active tab, as a click in the sidebar shows it (with history).
  private static func navigate(_ path: String) async throws -> JSONValue {
    let folder = try await openableFolder(path)
    let window = try frontWindow()
    window.activePane.navigate(to: folder)
    WindowService.activateApp()
    return describe(window, detailed: true)
  }

  private static func activateTab(_ number: Int) throws -> JSONValue {
    let window = try frontWindow()
    window.activate(try tab(number, of: window).id)
    WindowService.activateApp()
    return describe(window, detailed: true)
  }

  /// The last tab is refused rather than closing the window: the window and
  /// its sidebar are the user's, not something an assistant takes away.
  private static func closeTab(_ number: Int) throws -> JSONValue {
    let window = try frontWindow()
    guard window.close(try tab(number, of: window)) else {
      throw ScriptingContext.Failure.badInput(
        String(localized: "Tab \(number) is the only tab of the front window; it stays open."))
    }
    return describe(window, detailed: true)
  }

  private static func tab(_ number: Int, of window: WindowState) throws -> TabState {
    guard window.tabs.indices.contains(number - 1) else {
      throw ScriptingContext.Failure.badInput(
        String(
          localized:
            "The front window has no tab \(number); get_front_window lists its tabs by number."))
    }
    return window.tabs[number - 1]
  }

  /// Refused unless it is a folder: a stat within the network budget, off
  /// the main actor, so a dead share answers with an error instead of a hang.
  private static func openableFolder(_ path: String) async throws -> URL {
    let folder = try url(fromPath: path)
    let isFolder =
      (try? await NetworkIO.run(timeout: NetworkIO.statTimeout, path: folder.path) {
        FSAccess.isReadableDirectory(folder)
      }) ?? false
    guard isFolder else {
      throw ScriptingContext.Failure.badInput(
        String(localized: "\(folder.path) is not a folder Ocelot can open."))
    }
    return folder
  }

  /// Paths were checked by `AutomationRequest.parse`: absolute or "~/…".
  private static func url(fromPath path: String) throws -> URL {
    let expanded = (path as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/") else {
      throw ScriptingContext.Failure.badInput(String(localized: "Paths must be absolute."))
    }
    return URL(fileURLWithPath: expanded).standardizedFileURL
  }
}
