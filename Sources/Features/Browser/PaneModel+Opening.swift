import Foundation

/// Opening items: folders navigate, files and packages launch, links resolve first.
extension PaneModel {
  // MARK: Opening

  func open(_ ids: Set<FileItem.ID>) {
    // Return or a menu opened it: no rename after the click on the name
    slowClickRenameTask?.cancel()
    let chosen = items(for: ids)
    guard !chosen.isEmpty else { return }
    if chosen.count == 1, let only = chosen.first, openLink(only) { return }
    if chosen.count == 1, let only = chosen.first, openNetworkShare(only) { return }
    if chosen.count == 1, let only = chosen.first, only.canEnter {
      navigate(to: Self.enterURL(for: only))
      return
    }
    if let container = chosen.first(where: \.canEnter) {
      navigate(to: Self.enterURL(for: container))
    }
    openFiles(chosen)
  }

  /// Where entering an item leads: the folder itself, an archive's root, or
  /// for links: a symlink keeps its own path, an alias leads to
  /// the original, a link to an archive opens the archive it points to.
  static func enterURL(for item: FileItem) -> URL {
    if item.isArchive { return ArchiveURL.root(of: item.url) }
    if let link = item.link, let target = link.targetURL {
      if item.isLinkToArchive { return ArchiveURL.root(of: target) }
      if item.isLinkToFolder, link.kind == .alias { return target }
    }
    return item.url
  }

  func openSelection() { open(selection) }

  /// Hands each selected folder to `open` (a new window: windows belong to
  /// the App layer); from search results, each result's folder with the
  /// results in it selected.
  func openSelectionInNewWindows(
    _ open: (_ folder: URL, _ selecting: Set<FileItem.ID>) -> Void
  ) {
    if showsSearchResults {
      for folder in enclosingFoldersOfSelection.prefix(Self.maxEnclosingFoldersToOpen) {
        open(folder.url, folder.itemIDs)
      }
      return
    }
    for url in foldersToOpenElsewhere() { open(url, []) }
  }

  func openSelectionInNewTabs() {
    guard let window else { return }
    if showsSearchResults {
      for folder in enclosingFoldersOfSelection.prefix(Self.maxEnclosingFoldersToOpen) {
        window.newTab(startingAt: folder.url).activePane.selectWhenListed(folder.itemIDs)
      }
      return
    }
    for url in foldersToOpenElsewhere() { window.newTab(startingAt: url) }
  }

  /// The selected folders to open as tabs or windows, at most
  /// `maxEnclosingFoldersToOpen` (⌘A over hundreds of folders must not open
  /// hundreds of windows); a notice says when some were left.
  func foldersToOpenElsewhere() -> [URL] {
    let enterable = selectedItems.filter(\.canEnter)
    if enterable.count > Self.maxEnclosingFoldersToOpen {
      window?.post(
        String(
          localized: "Opened \(Self.maxEnclosingFoldersToOpen) of \(enterable.count) folders."),
        level: .info)
    }
    return enterable.prefix(Self.maxEnclosingFoldersToOpen).map(Self.enterURL(for:))
  }

  /// Selects `ids` once the listing in progress has landed, unless the user
  /// picked something meanwhile. For panes opened to show particular items.
  func selectWhenListed(_ ids: Set<FileItem.ID>) {
    Task { [weak self] in
      guard let self else { return }
      await self.reloadAndWait()
      guard self.selection.isEmpty else { return }
      self.selection = ids
    }
  }

  func revealInFinder(_ ids: Set<FileItem.ID>) {
    WorkspaceService.revealInFinder(items(for: ids).map(\.url))
  }

  /// An item shown in this pane: its folder, with the item selected.
  func reveal(_ url: URL) {
    let folder = url.deletingLastPathComponent()
    let path = url.standardizedFileURL.path
    Task {
      if currentURL != folder.standardizedFileURL { navigate(to: folder) }
      await reloadAndWait()
      selection = [path]
    }
  }
}
