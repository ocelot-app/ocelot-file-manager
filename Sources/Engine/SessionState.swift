import Foundation

/// Everything that survives a relaunch. Paths are plain strings: the app is
/// not sandboxed, so it needs no bookmarks to open them again.
public struct PaneSnapshot: Codable, Equatable, Sendable {
  public var path: String
  public var viewMode: String
  public init(path: String, viewMode: String) {
    self.path = path
    self.viewMode = viewMode
  }
}

public struct TabSnapshot: Codable, Equatable, Sendable {
  public var panes: [PaneSnapshot]
  public var layout: String
  public var activePaneIndex: Int
  public init(panes: [PaneSnapshot], layout: String, activePaneIndex: Int) {
    self.panes = panes
    self.layout = layout
    self.activePaneIndex = activePaneIndex
  }
}

public struct WindowSnapshot: Codable, Equatable, Sendable {
  public var tabs: [TabSnapshot]
  public var activeTabIndex: Int
  public init(tabs: [TabSnapshot], activeTabIndex: Int) {
    self.tabs = tabs
    self.activeTabIndex = activeTabIndex
  }
}

/// A path a module keeps with the session (`AppSaveState.moduleLists`): the
/// path for display, a bookmark to follow renames.
public struct BookmarkedPath: Codable, Equatable, Sendable {
  public var path: String
  public var bookmark: Data?
  public init(path: String, bookmark: Data? = nil) {
    self.path = path
    self.bookmark = bookmark
  }
}

public struct AppSaveState: Codable, Equatable, Sendable {
  public var version = 1
  /// Custom favorites only (system ones are rebuilt every launch).
  public var favorites: [String] = []
  public var windows: [WindowSnapshot] = []
  /// Lists of paths a module keeps with the session, by the module's key.
  /// The core reads none of them; a build without the module keeps them as
  /// they are, so they come back with the module.
  public var moduleLists: [String: [BookmarkedPath]] = [:]
  public init(
    favorites: [String] = [], windows: [WindowSnapshot] = [],
    moduleLists: [String: [BookmarkedPath]] = [:]
  ) {
    self.favorites = favorites
    self.windows = windows
    self.moduleLists = moduleLists
  }

  private enum CodingKeys: String, CodingKey {
    case version, favorites, windows, moduleLists
  }

  // Keys added after version 1 are optional on read, so older files still load.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(Int.self, forKey: .version)
    favorites = try c.decode([String].self, forKey: .favorites)
    windows = try c.decode([WindowSnapshot].self, forKey: .windows)
    moduleLists =
      try c.decodeIfPresent([String: [BookmarkedPath]].self, forKey: .moduleLists) ?? [:]
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(version, forKey: .version)
    try c.encode(favorites, forKey: .favorites)
    try c.encode(windows, forKey: .windows)
    try c.encode(moduleLists, forKey: .moduleLists)
  }
}

public enum PersistenceError: Error, Equatable {
  case newerVersion(Int)
}

/// Upper bounds for what the session keeps, with headroom. `UserDefaults`
/// refuses 4 MB per app; the whole state is kept under half of that, and
/// every list has a cap well above real use.
public enum SessionLimits {
  /// Typical: 5–30. The sidebar becomes unusable long before this.
  public static let maxFavorites = 200
  /// Typical: 1–3. Only the first window is restored anyway.
  public static let maxWindows = 10
  /// Typical: 5–20. Tabs beyond this are not saved (the active one always is).
  public static let maxTabsPerWindow = 50
  /// A session still over `budgetBytes` once bookmarks are dropped keeps
  /// this many tabs per window.
  public static let maxTabsPerWindowOverBudget = 10
  /// A tab shows at most two panes.
  public static let maxPanesPerTab = 2
  /// Typical: 5–50 paths per list; each bookmark is about 1–1.5 KB.
  public static let maxModuleListItems = 300
  /// Lists one session keeps for modules (one per feature that needs one).
  public static let maxModuleLists = 8
  /// A module's key is a short identifier, not text.
  public static let maxModuleKeyBytes = 64
  /// The kernel's PATH_MAX; longer strings are not paths.
  public static let maxPathBytes = 1_024
  /// Half of UserDefaults' hard 4 MB limit.
  public static let budgetBytes = 2 * 1_024 * 1_024

  /// The state as it may be saved: invalid entries dropped, lists capped, and
  /// when it is still too big, module-list bookmarks go first, then extra tabs.
  public static func apply(_ state: AppSaveState) -> AppSaveState {
    var capped = state
    capped.favorites = Array(unique(state.favorites.filter(isValidPath)).prefix(maxFavorites))
    capped.windows = Array(state.windows.prefix(maxWindows)).compactMap(cap)
    capped.moduleLists = capModuleLists(state.moduleLists)
    if encodedSize(capped) > budgetBytes {
      // the paths stay, renames are no longer followed
      capped.moduleLists = capped.moduleLists.mapValues { list in
        list.map { BookmarkedPath(path: $0.path) }
      }
    }
    if encodedSize(capped) > budgetBytes {
      capped.windows = capped.windows.compactMap { cap($0, tabs: maxTabsPerWindowOverBudget) }
    }
    return capped
  }

  /// Valid keys only, at most `maxModuleLists` of them (by key order, so the
  /// choice is stable), each list capped with oversized bookmarks dropped.
  private static func capModuleLists(_ lists: [String: [BookmarkedPath]]) -> [String:
    [BookmarkedPath]]
  {
    let keys = lists.keys.filter(isValidModuleKey).sorted().prefix(maxModuleLists)
    var capped: [String: [BookmarkedPath]] = [:]
    for key in keys {
      let entries = lists[key, default: []].filter { isValidPath($0.path) }
      capped[key] = entries.prefix(maxModuleListItems).map { entry in
        var kept = entry
        if let bookmark = entry.bookmark, bookmark.count > FileBookmarks.maxBookmarkBytes {
          kept.bookmark = nil
        }
        return kept
      }
    }
    return capped
  }

  private static let moduleKeyCharacters = Set(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")

  /// A short identifier ("shelf", "com.example.list"): ASCII letters, digits, dots, dashes.
  static func isValidModuleKey(_ key: String) -> Bool {
    !key.isEmpty && key.utf8.count <= maxModuleKeyBytes
      && key.allSatisfy(moduleKeyCharacters.contains)
  }

  static func isValidPath(_ path: String) -> Bool {
    path.hasPrefix("/") && !path.contains("\0") && path.utf8.count <= maxPathBytes
  }

  private static func unique(_ paths: [String]) -> [String] {
    var seen = Set<String>()
    return paths.filter { seen.insert($0).inserted }
  }

  /// Keeps up to `tabs` tabs, always including the active one; nil when nothing valid is left.
  private static func cap(_ window: WindowSnapshot) -> WindowSnapshot? {
    cap(window, tabs: maxTabsPerWindow)
  }

  private static func cap(_ window: WindowSnapshot, tabs limit: Int) -> WindowSnapshot? {
    // The first `limit` tabs — but the active tab always survives: if it lies
    // beyond the limit, it takes the last kept slot.
    var kept = Array(window.tabs.indices.prefix(limit))
    let active = window.activeTabIndex
    if window.tabs.indices.contains(active), !kept.contains(active), !kept.isEmpty {
      kept[kept.count - 1] = active
    }
    var tabs: [TabSnapshot] = []
    var activePosition = 0
    for index in kept {
      var tab = window.tabs[index]
      tab.panes = Array(tab.panes.filter { isValidPath($0.path) }.prefix(maxPanesPerTab))
      guard !tab.panes.isEmpty else { continue }  // nothing restorable in it
      tab.activePaneIndex = min(max(tab.activePaneIndex, 0), tab.panes.count - 1)
      if index == active { activePosition = tabs.count }
      tabs.append(tab)
    }
    guard !tabs.isEmpty else { return nil }
    return WindowSnapshot(tabs: tabs, activeTabIndex: activePosition)
  }

  static func encodedSize(_ state: AppSaveState) -> Int {
    (try? PropertyListEncoder().encode(state).count) ?? Int.max
  }
}

/// The session — custom favorites, windows and tabs, module lists — in the app's
/// own `UserDefaults` domain, not a file of its own: the preferences daemon
/// writes it atomically, even if the app crashes right after a change.
/// Everything saved goes through `SessionLimits`.
public struct PersistenceService: @unchecked Sendable {
  // @unchecked: UserDefaults is documented thread-safe; the struct holds nothing else mutable.
  let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  enum Key {
    static let version = "session.version"
    static let favorites = "session.favorites"
    static let windows = "session.windows"
    static let moduleLists = "session.moduleLists"
  }

  public static let currentVersion = 1

  /// The app's data folder: `~/Library/Application Support/OcelotFM` (plugins,
  /// templates, the database live here). Named by `AppIdentity.systemName`.
  public static var dataFolderURL: URL {
    applicationSupportURL.appendingPathComponent(AppIdentity.systemName, isDirectory: true)
  }

  public static var applicationSupportURL: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support")
  }

  /// Nil when nothing was ever saved. A session written by a newer Ocelot
  /// throws (never misread); a damaged part is dropped, the rest restores.
  public func load() throws -> AppSaveState? {
    guard defaults.object(forKey: Key.version) != nil else { return nil }
    let version = defaults.integer(forKey: Key.version)
    guard version <= Self.currentVersion else { throw PersistenceError.newerVersion(version) }
    let decoder = PropertyListDecoder()
    var state = AppSaveState()
    state.favorites = defaults.stringArray(forKey: Key.favorites) ?? []
    state.windows =
      defaults.data(forKey: Key.windows).flatMap {
        try? decoder.decode([WindowSnapshot].self, from: $0)
      } ?? []
    state.moduleLists =
      defaults.data(forKey: Key.moduleLists).flatMap {
        try? decoder.decode([String: [BookmarkedPath]].self, from: $0)
      } ?? [:]
    return SessionLimits.apply(state)
  }

  public func save(_ state: AppSaveState) throws {
    let capped = SessionLimits.apply(state)
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let windows = try encoder.encode(capped.windows)
    let moduleLists = try encoder.encode(capped.moduleLists)
    defaults.set(capped.favorites, forKey: Key.favorites)
    defaults.set(windows, forKey: Key.windows)
    defaults.set(moduleLists, forKey: Key.moduleLists)
    // last: a half-written session is never "found"
    defaults.set(Self.currentVersion, forKey: Key.version)
  }
}
