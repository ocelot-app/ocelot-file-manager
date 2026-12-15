import Foundation
import Observation

/// Which view every folder gets: a folder
/// follows the default until the user changes its view, sort or columns in
/// it; from then on it keeps its own. "Apply to All Folders" makes one
/// folder's view the default and forgets every folder's own.
///
/// Folder views live in FolderViewStore (the user's database), the default
/// in the app's settings. Reads come from a memory cache; writes are
/// coalesced and run in order, off the main actor.
@MainActor
@Observable
final class FolderViewSettings {
  /// Folder views kept in memory; beyond this the cache starts over (rows are re-read).
  static let cacheLimit = 512
  /// A column drag reports every point: a folder's write waits this long for the next change.
  static let writeDelay: Duration = .milliseconds(300)
  /// The factory columns' widths add up to this many points, so their shares fill the list.
  static let factoryReferenceWidth = 860.0

  /// Every folder without its own view looks like this.
  private(set) var defaultView: FolderView

  /// Panes to keep in step when a folder's view changes (set by the app).
  @ObservationIgnored var panes: () -> [PaneModel] = { [] }

  private enum Cached {
    case own(FolderView)
    case followsDefault
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let opening: Task<FolderViewStore?, Never>
  @ObservationIgnored private var cache: [String: Cached] = [:]
  @ObservationIgnored private var pending: [String: (url: URL, view: FolderView)] = [:]
  @ObservationIgnored private var flushTask: Task<Void, Never>?
  /// The last queued database write; each new one waits for it, so writes land in order.
  @ObservationIgnored private var lastWrite: Task<Void, Never>?

  /// `databaseURL` nil: views live in memory only (and die with the app).
  init(databaseURL: URL?, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    defaultView = Self.storedDefault(in: defaults)
    opening = Task.detached(priority: .userInitiated) {
      guard let databaseURL else { return nil }
      do {
        return try FolderViewStore(fileURL: databaseURL)
      } catch {
        NSLog("FolderViewSettings: folder views kept in memory only: %@", String(describing: error))
        return nil
      }
    }
  }

  /// Retires the pending timer; queued writes still finish.
  func retire() {
    flushTask?.cancel()
    flushTask = nil
  }

  /// How the folder at `url` looks, and whether that is its own view.
  func view(for url: URL) async -> (view: FolderView, isOwn: Bool) {
    let key = Self.key(for: url)
    if let cached = cache[key] { return resolved(cached) }
    var found: FolderView?
    if let store = await opening.value {
      let identity = await Self.identity(of: url)
      do {
        found = try await store.view(at: key, identity: identity)
      } catch {
        NSLog("FolderViewSettings: reading a folder view failed: %@", String(describing: error))
      }
    }
    // A change made while the database answered wins over what it read.
    if let cached = cache[key] { return resolved(cached) }
    let entry: Cached = found.map { .own($0) } ?? .followsDefault
    store(entry, for: key)
    return resolved(entry)
  }

  // MARK: Changes

  /// The user changed the view of the folder at `url` in `source`: it keeps
  /// this view from now on, and other panes showing it follow.
  func remember(_ view: FolderView, for url: URL, from source: PaneModel?) {
    let key = Self.key(for: url)
    store(.own(view), for: key)
    pending[key] = (url, view)
    scheduleFlush()
    for pane in panes() where pane !== source && pane.appliedFolderKey == key {
      pane.applyFolderView(view, isOwn: true)
    }
  }

  /// "Reset This Folder to Default".
  func forget(_ url: URL) {
    let key = Self.key(for: url)
    store(.followsDefault, for: key)
    pending[key] = nil
    enqueue { store in try await store.remove(path: key) }
    for pane in panes() where pane.appliedFolderKey == key {
      pane.applyFolderView(defaultView, isOwn: false)
    }
  }

  /// "Apply to All Folders": `view` becomes the default, every folder's own view is forgotten.
  func applyToAllFolders(_ view: FolderView) {
    defaultView = view.sanitized()
    saveDefault()
    cache = [:]
    pending = [:]
    enqueue { store in try await store.removeAll() }
    for pane in panes() { pane.applyFolderView(defaultView, isOwn: false) }
  }

  /// Settings ▸ "Reset All Folders": the factory view everywhere.
  func resetAllFolders() {
    applyToAllFolders(Self.factoryView(columns: FolderView.Columns()))
  }

  /// Every coalesced and queued write reaches the database (app termination, tests).
  func finishWrites() async {
    flushTask?.cancel()
    flushTask = nil
    flush()
    await lastWrite?.value
  }

  // MARK: Cache and writes

  private func resolved(_ entry: Cached) -> (view: FolderView, isOwn: Bool) {
    switch entry {
    case .own(let view): return (view, true)
    case .followsDefault: return (defaultView, false)
    }
  }

  private func store(_ entry: Cached, for key: String) {
    if cache[key] == nil, cache.count >= Self.cacheLimit { cache = [:] }
    cache[key] = entry
  }

  private func scheduleFlush() {
    flushTask?.cancel()
    flushTask = Task { [weak self] in
      try? await Task.sleep(for: Self.writeDelay)
      guard !Task.isCancelled else { return }
      self?.flush()
    }
  }

  private func flush() {
    let writes = pending
    pending = [:]
    for (key, write) in writes {
      let url = write.url
      let view = write.view
      enqueue { store in
        let identity = await Self.identity(of: url)
        try await store.save(view, at: key, identity: identity)
      }
    }
  }

  private func enqueue(_ write: @escaping @Sendable (FolderViewStore) async throws -> Void) {
    let previous = lastWrite
    let opening = opening
    lastWrite = Task {
      await previous?.value
      guard let store = await opening.value else { return }
      do {
        try await write(store)
      } catch {
        NSLog("FolderViewSettings: saving a folder view failed: %@", String(describing: error))
      }
    }
  }

  // MARK: Keys and identity

  /// File folders by path; archive folders by their archive URL.
  nonisolated static func key(for url: URL) -> String {
    url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
  }

  /// A stat, off the main actor; network folders are never probed (a slow
  /// server must not hold up navigation) and keep their view by path only.
  private nonisolated static func identity(of url: URL) async -> FolderIdentity? {
    guard url.isFileURL else { return nil }
    return await Task.detached(priority: .userInitiated) {
      MountTable.shared.isNetworkResolvingLinks(url) ? nil : FolderIdentity.probe(url)
    }.value
  }

  // MARK: Default

  private static let defaultKey = "folderViewDefault"

  /// List, Name ↑, the factory columns (or `columns`).
  static func factoryView(columns: FolderView.Columns = FolderView.Columns()) -> FolderView {
    FolderView(
      mode: ViewMode.list.rawValue, iconSide: 0, sortField: SortField.name.rawValue,
      ascending: true,
      columns: columns)
  }

  /// The saved default; until the user sets one, the factory view.
  private static func storedDefault(in defaults: UserDefaults) -> FolderView {
    if let data = defaults.data(forKey: defaultKey), data.count <= FolderViewStore.maxViewBytes,
      let view = try? JSONDecoder().decode(FolderView.self, from: data)
    {
      return view.sanitized()
    }
    return factoryView()
  }

  private func saveDefault() {
    do {
      defaults.set(try JSONEncoder().encode(defaultView), forKey: Self.defaultKey)
    } catch {
      NSLog("FolderViewSettings: saving the default view failed: %@", String(describing: error))
    }
  }
}
