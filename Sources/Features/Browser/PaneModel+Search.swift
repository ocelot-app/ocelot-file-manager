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
    showsSearchResults ? searchHits.sources[item.id] : nil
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
    return canRead(items) && items.contains(where: \.canEnter)
  }

  /// False for a share in a server's list that is not mounted: there is no
  /// folder yet, only its name. Opening it alone mounts it.
  func canRead(_ items: [FileItem]) -> Bool {
    !isNetworkServerView || items.allSatisfy(\.url.isFileURL)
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
    searchHits = SearchHits()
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
    let query = currentSearchQuery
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

  /// What is searched for now, the typed text included.
  var currentSearchQuery: SearchQuery {
    var query = searchFilters
    query.text = searchText
    // Spotlight does not index archives or servers
    if isInsideArchive || listsVirtually { query.field = .name }
    return query
  }

  // MARK: Results that stay true

  /// Something was renamed, removed, added or put back in Ocelot while the
  /// results show: the same search runs again unseen, and its results take
  /// the place of the old ones when it is done.
  func refreshSearchResults() {
    guard showsSearchResults else { return }
    let query = currentSearchQuery
    if listsVirtually {
      let matcher = SearchMatcher(query: query)
      var hits = SearchHits()
      hits.add(rawItems.filter { matcher.matches($0) }, from: .name)
      replaceSearchHits(with: hits)
      return
    }
    guard !isSearchRunning else { return }  // it reads the disk as it is now
    searchGeneration += 1
    let generation = searchGeneration
    let root = currentURL
    let hidden = includeHidden
    searchTask?.cancel()
    searchTask = Task { [weak self] in
      var hits = SearchHits()
      do {
        for try await event in SearchEngine().results(for: query, in: root, includeHidden: hidden) {
          guard !Task.isCancelled, generation == self?.searchGeneration else { return }
          if case .matches(let batch, let source) = event { hits.add(batch, from: source) }
          if hits.isFull { break }
        }
      } catch {
        return  // the results on screen stay; a search the user starts reports its errors
      }
      guard let self, generation == self.searchGeneration else { return }
      self.replaceSearchHits(with: hits)
    }
  }

  private func replaceSearchHits(with hits: SearchHits) {
    searchHits = hits
    searchCapped = hits.isFull
    showSearchHits()
  }

  private func showSearchHits() {
    items = sortSpec.sorted(searchResults)  // ≤ 2 000 rows: cheap enough to sort in place
    keepSelection(within: Set(searchHits.sources.keys))
  }

  /// Another program changed something inside `folders` (all when nil):
  /// results that are gone leave the list. A new match is not looked for — a
  /// disk changes all the time, and each look is a walk of the whole folder.
  func dropVanishedResults(in folders: Set<String>? = nil) {
    guard showsSearchResults, !listsVirtually, !isInsideArchive else { return }
    let asked = searchResults.map(\.url).filter { url in
      folders?.contains(url.deletingLastPathComponent().standardizedFileURL.path) ?? true
    }
    guard !asked.isEmpty else { return }
    let generation = searchGeneration
    Task { [weak self] in
      // A share that does not answer says nothing about its items.
      let gone = try? await NetworkIO.run(timeout: NetworkIO.statTimeout) {
        Set(asked.filter { FSIdentity.isGone($0) }.map(\.path))
      }
      guard let self, let gone, !gone.isEmpty, generation == self.searchGeneration else { return }
      self.searchHits.remove(gone)
      self.showSearchHits()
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
    searchHits = SearchHits()
    searchScanned = 0
    searchSkippedContents = false
    items = []
    selection = []
  }

  private func apply(_ event: SearchEvent) {
    switch event {
    case .progress(let scanned):
      searchScanned = scanned
    case .contentsUnavailable:
      searchSkippedContents = true
    case .matches(let batch, let source):
      guard searchHits.add(batch, from: source) else { return }
      searchCapped = searchHits.isFull
      showSearchHits()
    }
  }
}

/// What a search found so far, at most `PaneModel.maxSearchResults` items.
struct SearchHits {
  private(set) var items: [FileItem] = []
  /// id → which engine found it (name walk, Spotlight contents, or both).
  private(set) var sources: [FileItem.ID: SearchMatchSource] = [:]

  var isFull: Bool { items.count >= PaneModel.maxSearchResults }

  /// Two engines may report the same file: one row, with both sources.
  /// Returns whether a row was added.
  @discardableResult
  mutating func add(_ batch: [FileItem], from source: SearchMatchSource) -> Bool {
    let before = items.count
    for item in batch {
      if let existing = sources[item.id] {
        if existing != source { sources[item.id] = .both }
      } else if !isFull {
        items.append(item)
        sources[item.id] = source
      }
    }
    return items.count > before
  }

  mutating func remove(_ ids: Set<FileItem.ID>) {
    items.removeAll { ids.contains($0.id) }
    for id in ids { sources[id] = nil }
  }
}
