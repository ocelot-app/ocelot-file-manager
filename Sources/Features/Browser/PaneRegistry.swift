import Foundation

/// Weak directory of every PaneModel across windows and tabs, so file-operation
/// completion and undo can refresh the panes that show an affected folder.
@MainActor
final class PaneRegistry {
  private struct Weak { weak var pane: PaneModel? }
  private var entries: [Weak] = []

  func register(_ pane: PaneModel) {
    entries.removeAll { $0.pane == nil }
    entries.append(Weak(pane: pane))
  }

  /// Every pane, also those of background tabs (folder views keep them in step).
  var allPanes: [PaneModel] {
    entries.compactMap(\.pane)
  }

  var livePanes: [PaneModel] {
    entries.compactMap(\.pane).filter(\.isLive)
  }

  /// Live panes anywhere inside `archive` read it again: nothing watches
  /// an archive's contents, and the file was written anew.
  func reloadLivePanes(inside archive: URL) {
    for pane in livePanes
    where ArchiveURL.location(of: pane.currentURL)?.archiveFile.path == archive.path {
      pane.reload()
    }
  }

  /// Live panes showing one of `directories` reload now; background panes
  /// already reload on activation.
  func reloadLivePanes(showing directories: Set<URL>) {
    for pane in livePanes {
      if directories.contains(pane.currentURL) {
        pane.reload()
      } else if pane.showsSearchResults,
        directories.contains(where: { FSIdentity.path($0.path, isInside: pane.currentURL.path) })
      {
        pane.refreshSearchResults()
      }
    }
  }

  /// FSEvents reported changes in these folders (one batch). The panes' own
  /// kqueue watchers see entries come and go, but not changes to the items
  /// themselves — Finder tags set by another app, permissions, flags — so
  /// live panes showing a reported folder re-list as well (merged with any
  /// pending watcher reload: a busy folder is not listed twice).
  func fileSystemChanged(_ events: [FileSystemEvents.Event]) {
    var folders = Set<String>()
    var subtrees: [String] = []
    for event in events where !event.historyDone {
      let spellings = FileSystemChanges.aliases(of: event.path)
      folders.formUnion(spellings)
      if event.subtreeChanged { subtrees += spellings }
    }
    guard !folders.isEmpty else { return }
    var told = Set<ObjectIdentifier>()
    for window in livePanes.compactMap(\.window)
    where told.insert(ObjectIdentifier(window)).inserted {
      window.sidebar?.changedElsewhere(folders)
    }
    for pane in livePanes where pane.currentURL.isFileURL {
      let path = pane.currentURL.standardizedFileURL.path
      if folders.contains(path) || subtrees.contains(where: { FSIdentity.path(path, isInside: $0) })
      {
        pane.folderChangedElsewhere()
      }
      // A subtree that changed as a whole names no folder inside it.
      if pane.showsSearchResults {
        pane.dropVanishedResults(in: subtrees.isEmpty ? folders : nil)
      }
    }
  }
}
