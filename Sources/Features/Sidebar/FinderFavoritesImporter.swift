import Foundation

/// Sidebar ▸ "Import Favorites from Finder": Finder's sidebar folders join
/// Favorites (new ones only, in the order Finder lists them, up to the Favorites limit).
/// The answer is a notice for the window: a warning when nothing or not
/// everything could be imported.
@MainActor
enum FinderFavoritesImporter {
  struct Outcome: Equatable {
    let text: String
    let level: NoticeLevel
  }

  static func importFolders(
    into store: FavoritesStore,
    listFiles: [URL] = FinderFavorites.candidateFiles
  ) async -> Outcome {
    let result = await Task.detached(priority: .userInitiated) {
      () -> Result<[URL], FinderFavorites.ImportError> in
      do {
        return .success(try FinderFavorites.folders(listFiles: listFiles))
      } catch let error as FinderFavorites.ImportError {
        return .failure(error)
      } catch {
        return .failure(.malformed)
      }
    }.value
    switch result {
    case .failure(.noAccess):
      return warning(
        String(
          localized:
            "Ocelot cannot read Finder’s sidebar list: macOS keeps it private. Grant Full Disk Access in Settings ▸ Access & Startup, then try again."
        ))
    case .failure(.notFound):
      return warning(String(localized: "Finder’s sidebar list was not found."))
    case .failure(.malformed):
      return warning(String(localized: "Finder’s sidebar list could not be read."))
    case .success(let folders):
      return add(folders, to: store)
    }
  }

  private static func warning(_ text: String) -> Outcome { Outcome(text: text, level: .warning) }
  private static func info(_ text: String) -> Outcome { Outcome(text: text, level: .info) }

  private static func add(_ folders: [URL], to store: FavoritesStore) -> Outcome {
    let new = folders.filter { !store.isFavorite($0) }
    guard !new.isEmpty else {
      return info(String(localized: "Every folder in Finder’s sidebar is already in Favorites."))
    }
    var added = 0
    for folder in new {
      guard store.add(folder) else { break }
      added += 1
    }
    if added < new.count {
      return warning(
        String(
          localized:
            "Imported \(added) of \(new.count) folders from Finder’s sidebar: Favorites are full."
        ))
    }
    return info(String(localized: "Imported \(added) folders from Finder’s sidebar."))
  }
}
