import Foundation
import Observation

/// A bookmark in the sidebar's Favorites: any folder, removable
/// and reorderable; Desktop, Documents and Downloads are only the seeds.
struct FavoriteLocation: Identifiable, Hashable {
  let url: URL
  /// The folder name at first; the system's display name (localized) once it is known.
  var name: String
  /// The accent-tinted symbol the sidebar draws.
  var symbol: String
  var id: String { url.path }
}

/// App-wide favorites (shared by every window's sidebar), persisted via `onChange`.
/// Favorites are bookmarks: every one, the first ones included, can be removed.
@MainActor
@Observable
final class FavoritesStore {
  private(set) var favorites: [FavoriteLocation]
  /// Called with every bookmark's path, in order, after every change.
  var onChange: (([String]) -> Void)?

  /// The bookmarks a first launch starts with, and "Restore Default Favorites" brings back.
  nonisolated static var defaultURLs: [URL] {
    [StandardLocations.desktop, StandardLocations.documents, StandardLocations.downloads].compactMap
    { $0 }
  }

  init(paths: [String] = FavoritesStore.defaultURLs.map(\.path)) {
    var list: [FavoriteLocation] = []
    for path in paths.prefix(SessionLimits.maxFavorites) {
      let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
      guard !list.contains(where: { $0.id == url.path }) else { continue }
      list.append(Self.location(for: url))
    }
    favorites = list
    resolveDisplayNames(of: list.map(\.url))
  }

  /// The seeds keep their names and symbols; any other folder shows its own name.
  private static func location(for url: URL) -> FavoriteLocation {
    let path = url.path
    if path == StandardLocations.desktop?.path {
      return FavoriteLocation(
        url: url, name: String(localized: "Desktop"), symbol: "menubar.dock.rectangle")
    }
    if path == StandardLocations.documents?.path {
      return FavoriteLocation(url: url, name: String(localized: "Documents"), symbol: "doc")
    }
    if path == StandardLocations.downloads?.path {
      return FavoriteLocation(
        url: url, name: String(localized: "Downloads"), symbol: "arrow.down.circle")
    }
    return FavoriteLocation(url: url, name: url.lastPathComponent, symbol: "folder")
  }

  /// Localized display names read the disk: off the main actor, so a favorite
  /// on an unreachable share cannot hold up launch (the store is built before
  /// any window). Until then the sidebar shows the folder's own name.
  private func resolveDisplayNames(of urls: [URL]) {
    let others = urls.filter { url in !Self.defaultURLs.contains { $0.path == url.path } }
    guard !others.isEmpty else { return }
    Task { [weak self] in
      let names = await Task.detached(priority: .utility) {
        others.map { (path: $0.path, name: StandardLocations.displayName(for: $0)) }
      }.value
      guard let self else { return }
      for resolved in names {
        guard let index = self.favorites.firstIndex(where: { $0.id == resolved.path }) else {
          continue
        }
        self.favorites[index].name = resolved.name
      }
    }
  }

  var paths: [String] { favorites.map(\.url.path) }

  var isFull: Bool { favorites.count >= SessionLimits.maxFavorites }

  /// False when the list is full (SessionLimits.maxFavorites) — the caller tells the user.
  @discardableResult
  func add(_ url: URL) -> Bool {
    let standardized = url.standardizedFileURL
    // By path: "/a" and "/a/" (a URL marked as a directory) are one folder.
    guard !favorites.contains(where: { $0.id == standardized.path }) else { return true }
    guard !isFull else { return false }
    favorites.append(Self.location(for: standardized))
    resolveDisplayNames(of: [standardized])
    onChange?(paths)
    return true
  }

  func remove(_ id: FavoriteLocation.ID) {
    let before = favorites.count
    favorites.removeAll { $0.id == id }
    if favorites.count != before { onChange?(paths) }
  }

  /// A folder was renamed in Ocelot: its bookmark, and those of folders inside it, follow.
  func follow(from old: URL, to new: URL) {
    var changed = false
    for index in favorites.indices {
      let path = favorites[index].id
      guard
        let moved = FSIdentity.path(
          path, movedFrom: old.standardizedFileURL.path, to: new.standardizedFileURL.path)
      else { continue }
      favorites[index] = Self.location(for: URL(fileURLWithPath: moved, isDirectory: true))
      changed = true
    }
    if changed { onChange?(paths) }
  }

  /// Drag to reorder (Settings ▸ Sidebar).
  func move(fromOffsets source: IndexSet, toOffset destination: Int) {
    favorites.move(fromOffsets: source, toOffset: destination)
    onChange?(paths)
  }

  /// The seeds that are missing come back at the top, in their order; the
  /// user's own bookmarks stay as they are.
  func restoreDefaults() {
    let missing = Self.defaultURLs.filter { url in !favorites.contains { $0.id == url.path } }
    guard !missing.isEmpty else { return }
    favorites.insert(contentsOf: missing.map(Self.location(for:)), at: 0)
    onChange?(paths)
  }

  var lacksDefaults: Bool {
    Self.defaultURLs.contains { url in !favorites.contains { $0.id == url.path } }
  }

  func isFavorite(_ url: URL) -> Bool {
    favorites.contains { $0.id == url.standardizedFileURL.path }
  }

  func toggle(_ url: URL) {
    if isFavorite(url) { remove(url.standardizedFileURL.path) } else { add(url) }
  }
}
