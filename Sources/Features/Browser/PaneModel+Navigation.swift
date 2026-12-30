import Foundation

/// Moving between folders: history, Up, reloads, the active pane.
extension PaneModel {
  func navigate(to url: URL) {
    let target = url.standardizedFileURL
    guard target != currentURL else { return }
    history.visit(target)
    show(target)
  }

  func goBack() {
    guard let url = history.goBack() else { return }
    show(url)
  }

  func goForward() {
    guard let url = history.goForward() else { return }
    show(url)
  }

  func goUp() {
    guard let parent = parentURL else { return }
    let child = currentURL
    navigate(to: parent)
    // Re-select where we came from, so Up then Enter returns; leaving an archive selects the archive file.
    if let location = ArchiveURL.location(of: child), location.isRoot {
      selection = [location.archiveFile.standardizedFileURL.path]
    } else {
      selection = [child.path]
    }
  }

  /// Shows `url` (history already updated by the caller): pending watcher work
  /// and any running search belong to the old folder and are dropped.
  private func show(_ url: URL) {
    pacer.forgetChanges()
    dropFolderSizeRequests()  // the old folder's walks are nobody's business now
    currentURL = url
    selection = []
    abandonRename()  // its row belongs to the old folder
    becomeActive()
    if showsSearchResults { leaveSearch() }  // load() lists the new folder anyway
    if isInsideArchive || listsVirtually, searchFilters.field != .name {
      searchFilters.field = .name
    }  // no Spotlight there
    load()
  }

  func leaveSearch() {
    isLeavingSearchForNavigation = true
    searchText = ""  // didSet → searchTextChanged → endSearch without a re-sort
    isLeavingSearchForNavigation = false
  }

  func reload() { load() }

  /// File icons changed without a listing change (Settings ▸ File icons, a
  /// custom icon set or undone): every view draws its icons again.
  func iconsChanged() {
    iconRevision += 1
  }

  /// Cmd+R: re-list and re-request thumbnails for visible items; inside an
  /// archive the cached table of contents is dropped too.
  func hardReload() {
    iconRevision += 1
    let urls = items.map(\.url)
    Task { await ThumbnailService.shared.invalidate(urls) }
    if let location = ArchiveURL.location(of: currentURL) {
      ArchiveIndexCache.shared.forget(location.archiveFile)
    }
    load()
  }

  /// Reload and wait for the new listing (used after mutations).
  func reloadAndWait() async { await load().value }

  /// Becomes the tab's command target. Replaces container gestures (which broke
  /// Table selection) — called from user-driven state changes only.
  func becomeActive() {
    window?.propertiesFollowPane()
    window?.tab(containing: self)?.activate(self)
  }

  func clearSelection() { selection = [] }
  func selectAll() { selection = Set(items.map(\.id)) }
  func selectFirst() { if let first = items.first { selection = [first.id] } }
  func selectLast() { if let last = items.last { selection = [last.id] } }

  /// Cheap stat off the main actor; used by the breadcrumb before navigating.
  nonisolated func isDirectory(_ url: URL) async -> Bool { FSAccess.isDirectory(url) }

  nonisolated func isValidDirectory(_ url: URL) async -> Bool {
    FSAccess.isReadableDirectory(url)
  }
}
