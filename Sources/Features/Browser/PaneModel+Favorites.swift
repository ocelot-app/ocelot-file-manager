import Foundation

/// The current folder's place in Favorites (the sidebar's store).
extension PaneModel {
  // MARK: Favorites

  /// The folders Add to Favorites acts on: those among `items`, else the current one.
  func favoriteTargets(for items: [FileItem]) -> [URL] {
    let folders = items.filter(\.isNavigable).map(\.url)
    return folders.isEmpty ? [currentURL] : folders
  }

  func isFavorite(_ url: URL) -> Bool {
    window?.sidebar?.isFavorite(url) ?? false
  }

  func addSelectionToFavorites() {
    for target in favoriteTargets(for: selectedItems)
    where window?.sidebar?.addFavorite(target) == false {
      alertMessage = Self.favoritesFullMessage
      return
    }
  }

  static var favoritesFullMessage: String {
    String(
      localized:
        "Favorites are full (\(SessionLimits.maxFavorites) folders). Remove one to add another.")
  }
}
