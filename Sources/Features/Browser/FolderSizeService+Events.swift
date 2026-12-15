import Foundation
import Observation

/// Folder sizes kept true to the disk: watcher and FSEvents changes, moves, removals.
extension FolderSizeService {
  // MARK: Changes on disk

  /// Listings of `directories` changed (watchers, operations, undo): their
  /// numbers and their ancestors' are stale.
  func invalidate(_ directories: Set<URL>) {
    let paths = directories.filter(\.isFileURL).map(\.standardizedFileURL.path)
    guard !paths.isEmpty else { return }
    let changed = markStale(paths, subtrees: [])
    if let store { Task { try? await store.invalidate(paths) } }
    if changed { scheduleRevisit() }
  }

  /// Memory side of a change: stale numbers (still shown), running walks of
  /// those folders discarded, idle finishing allowed to try them again.
  /// Returns true when it touched something measured (or being measured).
  @discardableResult
  private func markStale(_ paths: [String], subtrees: [String]) -> Bool {
    var changed = false
    for path in subtrees where cache.markSubtreeStale(path) { changed = true }
    let affected = FolderSizeStore.selfAndAncestors(of: paths + subtrees)
    if cache.markStale(affected: affected) { changed = true }
    for path in affected {
      if let job = jobs[path] {
        job.discarded = true
        changed = true
      }
      finishingTried[path] = nil
    }
    return changed
  }

  // MARK: FSEvents

  /// Starts the stream: replays what changed since the stored event id, or —
  /// without usable history — forgets every stored size first. `paths` is
  /// "/" in the app (tests watch their sandbox); the app's own cache folder
  /// is excluded so its writes never invalidate anything.
  func watchFileSystem(with events: FileSystemEvents, paths: [String] = ["/"], excluding: [String])
    async
  {
    guard let store else { return }
    self.events = events
    let storedID = try? await store.metaValue(FileSystemChanges.Key.lastEventID)
    let storedVolume = try? await store.metaValue(FileSystemChanges.Key.volumeUUID)
    let probe = paths.first ?? "/"
    let currentVolume = await Task.detached { FileSystemEvents.eventDatabaseID(for: probe) }.value
    switch FileSystemChanges.startPoint(
      storedEventID: storedID, storedVolume: storedVolume, currentVolume: currentVolume)
    {
    case .resume(let from):
      historyReady = false
      armHistoryTimeout()
      events.start(paths: paths, since: from, excluding: excluding)
    case .forgetEverything:
      await forgetEverything()
      let now = FileSystemEvents.currentEventID
      try? await store.setMetaValue(String(now), for: FileSystemChanges.Key.lastEventID)
      if let currentVolume {
        try? await store.setMetaValue(currentVolume, for: FileSystemChanges.Key.volumeUUID)
      }
      events.start(paths: paths, since: nil, excluding: excluding)
    }
  }

  /// One coalesced batch from the stream (already on the main actor).
  func handle(_ events: [FileSystemEvents.Event]) {
    if events.contains(where: \.idsWrapped) {
      Task { await forgetEverything() }
      return
    }
    var paths: [String] = []
    var subtrees: [String] = []
    for event in events where !event.historyDone {
      let spellings = FileSystemChanges.aliases(of: event.path)
      if event.subtreeChanged { subtrees += spellings } else { paths += spellings }
    }
    let changed = markStale(paths, subtrees: subtrees)
    let lastID = events.map(\.id).max()
    if let store {
      // One task, in order: the rows go first, then the position — a crash in
      // between replays these events again, never skips them.
      Task {
        try? await store.invalidate(paths)
        for path in subtrees {
          try? await store.removeSubtree(path)
          try? await store.invalidate([path])
        }
        if let lastID {
          try? await store.setMetaValue(String(lastID), for: FileSystemChanges.Key.lastEventID)
        }
      }
    }
    if events.contains(where: \.historyDone) { historyFinished() }
    if changed { scheduleRevisit() }
  }

  private func armHistoryTimeout() {
    historyTimeoutTask?.cancel()
    historyTimeoutTask = Task { [weak self] in
      try? await Task.sleep(for: Self.historyTimeout)
      guard !Task.isCancelled, let self, !self.historyReady else { return }
      await self.forgetEverything()  // too much history: measure afresh instead
      self.historyFinished()
    }
  }

  private func historyFinished() {
    historyTimeoutTask?.cancel()
    historyReady = true
    let waiting = listingsWaitingForHistory
    listingsWaitingForHistory = []
    for listing in waiting { listingLoaded(listing.items, in: listing.folder) }
  }

  /// No history to trust: every stored and remembered size goes.
  func forgetEverything() async {
    cache.removeAll()
    lastWalk.removeAll()
    finishingTried.removeAll()
    try? await store?.removeAll()
    onChange?(Set(visibleByOwner.values.flatMap { $0.map(\.id) }))
    scheduleRevisit(after: .milliseconds(100))
  }

  /// A folder was renamed or moved by Ocelot: same sizes, new path.
  func folderMoved(from source: URL, to destination: URL) {
    let from = source.standardizedFileURL.path
    let to = destination.standardizedFileURL.path
    cache.moveSubtree(from: from, to: to)
    if let store { Task { try? await store.moveSubtree(from: from, to: to) } }
  }

  /// A folder went to the Trash or was deleted.
  func folderRemoved(_ url: URL) {
    let path = url.standardizedFileURL.path
    cache.removeSubtree(path)
    if let store { Task { try? await store.removeSubtree(path) } }
  }
}
