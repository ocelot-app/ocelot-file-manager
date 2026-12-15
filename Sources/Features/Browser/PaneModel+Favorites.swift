import Foundation

/// The current folder's place in Favorites (the sidebar's store).
extension PaneModel {
  // MARK: Favorites

  /// The folder Add to Favorites acts on: the single folder among `items`, else the current one.
  func favoriteTarget(for items: [FileItem]) -> URL {
    let folders = items.filter(\.isNavigable)
    return folders.count == 1 ? folders[0].url : currentURL
  }

  func isFavorite(_ url: URL) -> Bool {
    window?.sidebar?.isFavorite(url) ?? false
  }

  func addSelectionToFavorites() {
    let folders = selectedItems.filter(\.isNavigable).map(\.url)
    let targets = folders.isEmpty ? [currentURL] : folders
    for target in targets where window?.sidebar?.addFavorite(target) == false {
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
