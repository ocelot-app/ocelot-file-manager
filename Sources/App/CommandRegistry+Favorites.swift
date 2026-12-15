import Foundation

extension CommandID {
  static let importFinderFavorites = CommandID("ocelot.favorites.importFromFinder")
}

extension CommandRegistry {
  /// Sidebar ▸ Favorites context menu; the outcome shows as a notice in the window.
  func registerFavoritesImport(into store: FavoritesStore) {
    register(Self.menuBar(.importFinderFavorites, "Import Favorites from Finder")) { _, pane in
      Task { @MainActor in
        let outcome = await FinderFavoritesImporter.importFolders(into: store)
        pane.window?.post(outcome.text, level: outcome.level)
      }
    }
  }
}
