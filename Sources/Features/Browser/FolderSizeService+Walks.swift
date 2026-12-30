import Foundation
import Observation

/// Walks: the queue, budgets, idle finishing, results and their persistence.
extension FolderSizeService {
  // MARK: Walks

  func budget(for kind: Kind) -> FolderSizer.Budget {
    switch kind {
    case .listing: return listingBudget
    case .finishing: return finishingBudget
    case .properties: return .unlimited
    }
  }

  func pump() {
    if isPaused() {
      retryLater()
      return
    }
    while runningCount < Self.maxConcurrent, let path = nextRunnable() {
      guard let job = jobs[path] else { continue }
      runningCount += 1
      walksStarted += 1
      job.task = Task { [weak self] in await self?.run(job, path: path) }
    }
    if runningCount == 0, queue.isEmpty { startIdleFinishing() }
  }

  /// Takes the first queued walk that may start now: long (finishing-budget)
  /// walks wait while `maxConcurrentFinishing` of them run. Dead entries are dropped.
  private func nextRunnable() -> String? {
    let longOnesRunning = jobs.values.filter { $0.task != nil && $0.kind == .finishing }.count
    queue.removeAll { jobs[$0]?.task != nil || jobs[$0] == nil }
    guard
      let index = queue.firstIndex(where: {
        jobs[$0]?.kind != .finishing || longOnesRunning < Self.maxConcurrentFinishing
      })
    else { return nil }
    return queue.remove(at: index)
  }

  /// Everything on screen has a number and nothing runs: finish one lower
  /// bound that a pane shows, unless it was already tried at this date.
  private func startIdleFinishing() {
    guard backgroundEnabled else { return }
    for (owner, items) in visibleByOwner {
      for item in items where jobs[item.id] == nil {
        guard let entry = cachedEntry(for: item), !entry.complete, !entry.stale,
          finishingTried[item.id] != entry.mtime
        else { continue }
        enqueue([item], owner: owner, kind: .finishing)
        return
      }
    }
  }

  /// While paused, look again later — also when the queue is empty but a
  /// pane shows folders: idle finishing is only queued once the pause is over
  /// (it was interrupted by the very operation that caused the pause).
  private func retryLater() {
    guard retryTask == nil, !queue.isEmpty || !visibleByOwner.isEmpty else { return }
    let delay = timing.pausedRetry
    retryTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self else { return }
      self.retryTask = nil
      self.pump()
    }
  }

  private func run(_ job: Job, path: String) async {
    // Only Properties' unbudgeted walks report a live total. The closure runs
    // on the walking thread: it carries the job's identity, not the job.
    var progress: (@Sendable (FolderSizer.Totals) -> Void)?
    if job.budget == .unlimited {
      progress = Self.liveReporter(for: self, path: path, jobID: ObjectIdentifier(job))
    }
    let url = job.url
    // Subfolders already measured completely are not walked again (the same
    // trust the column gives them: their own modification date matches).
    let cache = self.cache
    let reuse: FolderSizer.Reuse = { subfolder, mtime in
      guard
        let entry = cache.entry(for: subfolder, mtime: Date(timeIntervalSinceReferenceDate: mtime)),
        entry.complete
      else { return nil }
      return FolderSizer.Totals(
        bytes: entry.bytes, files: entry.files, folders: entry.folders,
        hasUnreadable: entry.hasUnreadable)
    }
    let started = Date()
    let outcome = await FolderSizer.size(
      of: url, budget: job.budget, reuse: reuse, progress: progress)
    let volume = await Task.detached { Self.volume(of: url) }.value
    if !outcome.cancelled { lastWalk[path] = (Date(), Date().timeIntervalSince(started)) }
    finish(path, job: job, outcome: outcome, volume: volume)
  }

  private nonisolated static func liveReporter(
    for service: FolderSizeService, path: String,
    jobID: ObjectIdentifier
  ) -> @Sendable (FolderSizer.Totals) -> Void {
    { [weak service] partial in
      let bytes = partial.bytes
      Task { @MainActor in service?.updateLiveTotal(path, jobID: jobID, bytes: bytes) }
    }
  }

  private func updateLiveTotal(_ path: String, jobID: ObjectIdentifier, bytes: Int64) {
    // a late report of a finished walk
    guard let job = jobs[path], ObjectIdentifier(job) == jobID else { return }
    liveTotals[path] = bytes
  }

  /// Finished subfolders are kept even from a cancelled walk (scrolled away,
  /// a copy started): the next walk reuses them. A folder that changed while
  /// it was walked (~/Library, caches — always, on a live system) still shows
  /// the number, marked stale and not stored; its next walk waits its turn.
  /// Throwing it away left busy folders at "—" forever, walked in a loop.
  private func finish(_ path: String, job: Job, outcome: FolderSizer.Outcome, volume: String?) {
    runningCount -= 1
    if jobs[path] === job { jobs[path] = nil }  // a newer job for the same path keeps its slot
    liveTotals[path] = nil
    if job.discarded {
      if !outcome.cancelled {
        let total = outcome.total
        cache.store(
          FolderSizeCache.Entry(
            mtime: FolderSizeCache.seconds(job.mtime), bytes: total.bytes, files: total.files,
            folders: total.folders, complete: total.complete,
            hasUnreadable: total.hasUnreadable, stale: true), for: path)
      }
      scheduleRevisit()
    } else {
      for subtotal in outcome.subtotals {
        record(
          subtotal.result, path: subtotal.path,
          mtime: Date(timeIntervalSinceReferenceDate: subtotal.mtime), volume: volume)
      }
      if !outcome.cancelled {
        record(outcome.total, path: path, mtime: job.mtime, volume: volume)
        if job.kind == .finishing {
          // done, or a minute was not enough
          finishingTried[path] = FolderSizeCache.seconds(job.mtime)
        }
      }
    }
    onChange?([path])
    pump()
  }

  private func record(_ result: FolderSizer.Totals, path: String, mtime: Date?, volume: String?) {
    cache.store(result, for: path, mtime: mtime)
    guard store != nil, let volume else { return }
    pendingRows.append(
      FolderSizeStore.Row(
        path: path, volume: volume, mtime: FolderSizeCache.seconds(mtime),
        bytes: result.bytes, files: result.files, folders: result.folders,
        complete: result.complete, hasUnreadable: result.hasUnreadable))
    scheduleFlush()
  }

  // MARK: Persistence

  private func scheduleFlush() {
    guard flushTask == nil else { return }
    let delay = timing.flushDelay
    flushTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      await self?.flushNow()
    }
  }

  /// Writes the pending rows in one transaction (also at quit).
  func flushNow() async {
    flushTask = nil
    guard let store, !pendingRows.isEmpty else { return }
    let rows = pendingRows
    pendingRows = []
    do { try await store.upsert(rows) } catch {
      NSLog("FolderSizeService: saving sizes failed: %@", String(describing: error))
    }
  }

  /// The volume a folder lives on, so a different disk at the same path never matches.
  nonisolated static func volume(of url: URL) -> String? {
    (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
  }
}
