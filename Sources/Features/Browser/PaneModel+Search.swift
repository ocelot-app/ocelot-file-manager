import Foundation

/// Search session: a name walk, a Spotlight contents query, or both merged.
/// A new keystroke or filter restarts it; `searchGeneration` makes late
/// events of a superseded search harmless.
extension PaneModel {
  func requestSearchFocus() { isSearchFieldPresented = true }

  func clearSearch() {
    if !searchText.isEmpty { searchText = "" }
  }

  func matchSource(for item: FileItem) -> SearchMatchSource? {
    showsSearchResults ? searchMatchSources[item.id] : nil
  }

  /// A folder holding search results, with the results found in it.
  struct EnclosingFolder: Equatable {
    let url: URL
    var itemIDs: Set<FileItem.ID>
  }

  /// One tab or window per folder: past this a selection is a slip (⌘A over
  /// the results), not a request to open dozens of windows.
  static let maxEnclosingFoldersToOpen = 10

  /// Open in New Tab / Window from search results shows each selected result
  /// in its own folder, selected there: every folder once, in selection order.
  var enclosingFoldersOfSelection: [EnclosingFolder] { enclosingFolders(of: selectedItems) }

  func enclosingFolders(of items: [FileItem]) -> [EnclosingFolder] {
    var folders: [EnclosingFolder] = []
    var indexByFolder: [URL: Int] = [:]
    for item in items {
      let folder = item.url.deletingLastPathComponent().standardizedFileURL
      if let index = indexByFolder[folder] {
        folders[index].itemIDs.insert(item.id)
      } else {
        indexByFolder[folder] = folders.count
        folders.append(EnclosingFolder(url: folder, itemIDs: [item.id]))
      }
    }
    return folders
  }

  /// Search results open in their folders; a plain listing opens the folders themselves.
  func canOpenElsewhere(_ items: [FileItem]) -> Bool {
    if showsSearchResults {
      let folders = enclosingFolders(of: items)
      return !folders.isEmpty && folders.count <= Self.maxEnclosingFoldersToOpen
    }
    return items.contains(where: \.canEnter)
  }

  func searchTextChanged() {
    if showsSearchResults {
      restartSearch(debounce: true)
    } else {
      endSearch(resortListing: !isLeavingSearchForNavigation)
    }
  }

  /// Stops the running search and forgets its results. The plain listing comes
  /// back through `resort()` — unless the caller is about to load another folder.
  func endSearch(resortListing: Bool) {
    searchGeneration += 1
    searchTask?.cancel()
    searchTask = nil
    isSearchRunning = false
    searchCapped = false
    searchResults = []
    searchMatchSources = [:]
    searchResultIDs = []
    searchScanned = 0
    selection = []
    if resortListing {
      resort()
      restoreFolderViewAfterSearch()
    }
  }

  func restartSearch(debounce: Bool) {
    searchGeneration += 1
    let generation = searchGeneration
    searchTask?.cancel()
    var query = searchFilters
    query.text = searchText
    // Spotlight does not index archives or servers
    if isInsideArchive || listsVirtually { query.field = .name }
    if listsVirtually {
      searchListing(query)  // a server's folder or a tag, as listed: no walk, no index
      return
    }
    let root = currentURL
    let hidden = includeHidden
    searchTask = Task { [weak self] in
      if debounce { try? await Task.sleep(for: Self.searchDebounce) }
      guard !Task.isCancelled, let self, generation == self.searchGeneration else { return }
      self.beginSearchSession()
      do {
        // A superseded search (new keystroke, changed filter, closed tab) is
        // cancelled through the stream's termination → the walk stops; its late
        // events fail the generation check and never touch the pane.
        for try await event in SearchEngine().results(for: query, in: root, includeHidden: hidden) {
          guard !Task.isCancelled, generation == self.searchGeneration else { return }
          self.apply(event)
          if self.searchCapped { break }
        }
      } catch {
        if generation == self.searchGeneration {
          self.alertMessage = String(localized: "Search failed: \(ErrorText.message(for: error))")
        }
      }
      if generation == self.searchGeneration { self.isSearchRunning = false }
    }
  }

  /// Search on a server = the current listing narrowed by the query.
  private func searchListing(_ query: SearchQuery) {
    let matcher = SearchMatcher(query: query)
    let hits = rawItems.filter { matcher.matches($0) }
    beginSearchSession()
    apply(.matches(hits, source: .name))
    isSearchRunning = false
  }

  private func beginSearchSession() {
    isSearchRunning = true
    searchCapped = false
    searchResults = []
    searchMatchSources = [:]
    searchResultIDs = []
    searchScanned = 0
    items = []
    selection = []
  }

  private func apply(_ event: SearchEvent) {
    switch event {
    case .progress(let scanned):
      searchScanned = scanned
    case .matches(let batch, let source):
      let fresh = merge(batch, from: source)
      guard !fresh.isEmpty else { return }
      searchResults += fresh
      if searchResults.count >= Self.maxSearchResults {
        searchResults = Array(searchResults.prefix(Self.maxSearchResults))
        searchCapped = true
      }
      items = sortSpec.sorted(searchResults)  // ≤ 2 000 rows: cheap enough to sort in place
    }
  }

  /// Two engines may report the same file: keep one row, remember both sources.
  private func merge(_ batch: [FileItem], from source: SearchMatchSource) -> [FileItem] {
    var fresh: [FileItem] = []
    for item in batch {
      if searchResultIDs.insert(item.id).inserted {
        fresh.append(item)
        searchMatchSources[item.id] = source
      } else if let existing = searchMatchSources[item.id], existing != source {
        searchMatchSources[item.id] = .both
      }
    }
    return fresh
  }
}
