import Foundation
import Observation

/// App-wide folder sizes, with no "Calculate Size" button. The list measures only the folders a pane SHOWS, under a time
/// budget; Properties measure their folder with no budget and a live total.
/// One walk per folder however many panes ask, at most `maxConcurrent` at a
/// time, none while a copy or move runs. When everything on screen has a
/// number and nothing else runs, lower bounds ("> 12 GB") on screen are
/// finished one at a time (idle finishing, a minute each at most).
///
/// Freshness: changes anywhere on disk arrive through one FSEvents stream
/// (also those made while Ocelot was not running, replayed from the stored
/// event id). A changed folder and its ancestors turn stale: the number stays
/// visible and is measured again when on screen, no more often than ten times
/// its last walk took (at least every `Timing.minimumRewalkInterval`), so a home
/// folder with constant background writes is not re-walked in a loop. Results live in memory
/// (`FolderSizeCache`) for the main actor and in the cache database
/// (`FolderSizeStore`) across launches, written in batches.
@MainActor
@Observable
final class FolderSizeService {
  /// Two walks at once: the visible column fills steadily without starving listings and thumbnails.
  static let maxConcurrent = 2
  /// How long the service waits between steps. One value for the app; tests
  /// use `fast`, the same order of events with a tenth of the waiting.
  struct Timing {
    /// New results reach the database this long after the first one of a batch.
    var flushDelay: Duration = .seconds(1)
    /// While an operation runs, the queue is looked at again this often.
    var pausedRetry: Duration = .seconds(1)
    /// Stale folders on screen are looked at again after changes settle this long.
    var revisitDelay: Duration = .seconds(3)
    /// A folder is walked again at most this often, or `rewalkCostFactor`
    /// times its last walk if that is longer.
    var minimumRewalkInterval: TimeInterval = 5
    /// A slow walk earns a longer rest: a folder that takes 2 s is walked
    /// again after 20 s at the earliest, so busy disks are not kept busy.
    var rewalkCostFactor: TimeInterval = 10

    /// Tests: a walk slowed by a loaded machine must not push the next one
    /// past the test's patience, so the cost factor is small too.
    static let fast = Timing(
      flushDelay: .milliseconds(100), pausedRetry: .milliseconds(100),
      revisitDelay: .milliseconds(300), minimumRewalkInterval: 0.5, rewalkCostFactor: 2)
  }

  @ObservationIgnored var timing = Timing()
  /// Walks with the finishing budget (up to a minute) that may run at once:
  /// the other slot stays free for folders that have no number yet.
  static let maxConcurrentFinishing = 1
  /// Replaying history that takes longer than this is abandoned: everything is measured afresh.
  static let historyTimeout: Duration = .seconds(10)

  let cache: FolderSizeCache
  /// Paths whose state changed (a walk started, landed or was dropped); the
  /// app fans this out to the live panes.
  @ObservationIgnored var onChange: ((Set<String>) -> Void)?
  /// True while a copy or move runs: no new walks start (they would compete for the disk).
  @ObservationIgnored var isPaused: () -> Bool = { false }
  /// Settings ▸ "Calculate folder sizes in the background", as
  /// `FolderSizeSwitch` resolves it. Off: the list
  /// starts no walks (no first count, no idle finishing, no re-walk of
  /// changed folders); Properties still measure their folder. Switching
  /// takes effect at once.
  @ObservationIgnored var backgroundEnabled = true {
    didSet {
      guard backgroundEnabled != oldValue else { return }
      if backgroundEnabled {
        for (owner, items) in visibleByOwner { setVisible(items, owner: owner) }
      } else {
        stopBackgroundWalks()
      }
      // "—" for numbers nobody will refresh
      onChange?(Set(visibleByOwner.values.flatMap { $0.map(\.id) }))
    }
  }
  /// Background sizes are off only because the app lacks Full Disk Access
  /// (`FolderSizeSwitch`): the list's Size header says so.
  var waitsForDiskAccess = false
  /// Running totals of unbudgeted walks (Properties), by path.
  var liveTotals: [String: Int64] = [:]
  /// Budgets, settable so tests can use small trees.
  @ObservationIgnored var listingBudget = FolderSizer.Budget.listing
  @ObservationIgnored var finishingBudget = FolderSizer.Budget.finishing

  enum Kind { case listing, finishing, properties }

  final class Job {
    let url: URL
    let mtime: Date?
    let kind: Kind
    let budget: FolderSizer.Budget
    var owners: Set<UUID>
    var task: Task<Void, Never>?
    /// The folder changed while the walk ran: its numbers must not be stored.
    var discarded = false

    init(url: URL, mtime: Date?, kind: Kind, budget: FolderSizer.Budget, owner: UUID) {
      self.url = url
      self.mtime = mtime
      self.kind = kind
      self.budget = budget
      owners = [owner]
    }
  }

  /// What each pane shows right now: idle finishing picks its lower bounds from here.
  @ObservationIgnored var visibleByOwner: [UUID: [FileItem]] = [:]
  /// Folders already finished (or given up on) this session, with the date they had.
  @ObservationIgnored var finishingTried: [String: TimeInterval] = [:]
  /// When each folder's last walk ended and how long it took (rate limit for stale re-walks).
  @ObservationIgnored var lastWalk: [String: (end: Date, duration: TimeInterval)] = [:]
  @ObservationIgnored private var revisitTask: Task<Void, Never>?
  /// When the pending revisit fires. A later request never postpones an
  /// earlier one: on a live system FSEvents batches arrive every couple of
  /// seconds, and a restarting debounce would never fire at all.
  @ObservationIgnored private var revisitAt: Date?
  /// False while FSEvents history is being replayed: stored rows may be outdated until it is done.
  @ObservationIgnored var historyReady = true
  @ObservationIgnored var listingsWaitingForHistory: [(items: [FileItem], folder: URL)] = []
  @ObservationIgnored var historyTimeoutTask: Task<Void, Never>?
  /// The stream lives as long as the service.
  @ObservationIgnored var events: FileSystemEvents?
  /// Walks started so far (tests use it to prove the rate limit).
  @ObservationIgnored var walksStarted = 0

  @ObservationIgnored var store: FolderSizeStore?
  @ObservationIgnored var jobs: [String: Job] = [:]
  @ObservationIgnored var queue: [String] = []
  /// Walks running now (tests check the limit on long walks).
  @ObservationIgnored var runningCount = 0
  @ObservationIgnored var retryTask: Task<Void, Never>?
  @ObservationIgnored var pendingRows: [FolderSizeStore.Row] = []
  @ObservationIgnored var flushTask: Task<Void, Never>?

  init(cache: FolderSizeCache = FolderSizeCache(), store: FolderSizeStore? = nil) {
    self.cache = cache
    self.store = store
  }

  /// The database is opened off the main actor at launch and handed over here.
  func attach(_ store: FolderSizeStore) {
    self.store = store
  }

  // MARK: Reading (main actor, memory only)

  func cachedEntry(for item: FileItem) -> FolderSizeCache.Entry? {
    guard item.isNavigable, item.url.isFileURL else { return nil }
    return cache.entry(for: item.id, mtime: item.modified)
  }

  func isComputing(_ path: String) -> Bool { jobs[path] != nil }

  /// Every measured folder among `items`, for a size sort.
  func knownSizes(for items: [FileItem]) -> [FileItem.ID: Int64] {
    var sizes: [FileItem.ID: Int64] = [:]
    for item in items {
      if let entry = cachedEntry(for: item) { sizes[item.id] = entry.bytes }
    }
    return sizes
  }

  // MARK: Listings

  /// A pane listed `folder`: what the database knows about its subfolders
  /// comes into memory (only rows measured on the same volume, with the
  /// modification date the listing shows).
  func listingLoaded(_ items: [FileItem], in folder: URL) {
    guard let store, folder.isFileURL else { return }
    guard historyReady else {
      listingsWaitingForHistory.append((items, folder))
      return
    }
    let mtimes = Dictionary(
      items.filter(\.isNavigable).map { ($0.id, $0.modified) },
      uniquingKeysWith: { first, _ in first })
    guard !mtimes.isEmpty else { return }
    let parent = folder.path
    Task { [weak self] in
      let volume = await Task.detached { Self.volume(of: folder) }.value
      guard let volume, let rows = try? await store.rows(parent: parent) else { return }
      guard let self else { return }
      var landed = Set<String>()
      for row in rows where row.volume == volume {
        guard let mtime = mtimes[row.path],
          FolderSizeCache.sameMtime(row.mtime, FolderSizeCache.seconds(mtime))
        else { continue }
        self.cache.store(
          FolderSizeCache.Entry(
            mtime: row.mtime, bytes: row.bytes, files: row.files,
            folders: row.folders, complete: row.complete, hasUnreadable: row.hasUnreadable),
          for: row.path)
        landed.insert(row.path)
      }
      guard !landed.isEmpty else { return }
      try? await store.touch(Array(landed))
      self.onChange?(landed)
    }
  }

  /// The folders a pane shows right now (list rows on screen). Walks only
  /// this owner wanted and that scrolled away are cancelled.
  func setVisible(_ items: [FileItem], owner: UUID) {
    let folders = items.filter { $0.isNavigable && $0.url.isFileURL }
    let wanted = Set(folders.map(\.id))
    visibleByOwner[owner] = folders.isEmpty ? nil : folders
    guard backgroundEnabled else {
      release(owner: owner, keeping: [])
      return
    }
    release(owner: owner, keeping: wanted)
    enqueue(folders.filter { walkKind(for: $0) == .listing }, owner: owner, kind: .listing)
    enqueue(folders.filter { walkKind(for: $0) == .finishing }, owner: owner, kind: .finishing)
    scheduleRevisitForLaterStale(folders)
  }

  /// A folder without a number gets a quick budgeted walk. A stale one gets,
  /// when its turn comes, a walk with the finishing budget: a folder that
  /// keeps changing (~/Documents under iCloud sync) would otherwise be
  /// re-walked within the quick budget forever and never get past "> 2 GB",
  /// because idle finishing leaves stale numbers alone.
  private func walkKind(for item: FileItem) -> Kind? {
    guard let entry = cachedEntry(for: item) else { return .listing }
    guard entry.stale, rewalkDue(item.id) <= Date() else { return nil }
    return .finishing
  }

  /// When `path` may be walked again: `rewalkCostFactor` times its last walk after it ended, at least `minimumRewalkInterval`.
  private func rewalkDue(_ path: String) -> Date {
    guard let last = lastWalk[path] else { return .distantPast }
    return last.end.addingTimeInterval(
      max(timing.minimumRewalkInterval, timing.rewalkCostFactor * last.duration))
  }

  /// Stale folders on screen whose turn has not come yet get a revisit at that time.
  private func scheduleRevisitForLaterStale(_ folders: [FileItem]) {
    let waiting = folders.filter { cachedEntry(for: $0)?.stale == true && jobs[$0.id] == nil }.map {
      rewalkDue($0.id)
    }
    guard let earliest = waiting.filter({ $0 > Date() }).min() else { return }
    scheduleRevisit(after: max(.milliseconds(100), .seconds(earliest.timeIntervalSinceNow)))
  }

  func scheduleRevisit() {
    scheduleRevisit(after: timing.revisitDelay)
  }

  func scheduleRevisit(after delay: Duration) {
    let fireAt = Date().addingTimeInterval(
      TimeInterval(delay.components.seconds) + TimeInterval(delay.components.attoseconds) / 1e18)
    if let pending = revisitAt, revisitTask != nil, pending <= fireAt { return }
    revisitTask?.cancel()
    revisitAt = fireAt
    revisitTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      self.revisitTask = nil
      self.revisitAt = nil
      for (owner, items) in self.visibleByOwner { self.setVisible(items, owner: owner) }
    }
  }

  /// Properties: one folder, no budget, a live total. A budgeted walk of the
  /// same folder (or a stored lower bound) is replaced by a complete one.
  func measure(_ item: FileItem, owner: UUID) {
    release(owner: owner, keeping: [item.id])
    guard item.isNavigable, item.url.isFileURL else { return }
    if let entry = cachedEntry(for: item), entry.complete, !entry.stale { return }
    if let job = jobs[item.id], job.kind != .properties {
      job.owners.remove(owner)
      job.task?.cancel()
      jobs[item.id] = nil
      queue.removeAll { $0 == item.id }
    }
    enqueue([item], owner: owner, kind: .properties)
  }

  /// The owner went away (pane left the folder, Properties closed).
  func cancel(owner: UUID) {
    visibleByOwner[owner] = nil
    release(owner: owner, keeping: [])
  }

  /// The setting was switched off: every walk the list started stops (what
  /// they finished so far is kept); Properties' walks go on.
  private func stopBackgroundWalks() {
    for (path, job) in jobs where job.kind != .properties {
      jobs[path] = nil
      job.task?.cancel()
      queue.removeAll { $0 == path }
    }
  }

  /// A copy or move started: idle finishing yields the disk at once (what it
  /// finished so far is kept); it resumes when the operation is over.
  func interruptBackgroundWork() {
    for (path, job) in jobs where job.kind == .finishing {
      jobs[path] = nil
      job.task?.cancel()
      queue.removeAll { $0 == path }
    }
  }

  private func release(owner: UUID, keeping kept: Set<String>) {
    var dropped = Set<String>()
    for (path, job) in jobs where job.owners.contains(owner) && !kept.contains(path) {
      job.owners.remove(owner)
      guard job.owners.isEmpty else { continue }
      jobs[path] = nil
      if let task = job.task { task.cancel() } else { queue.removeAll { $0 == path } }
      liveTotals[path] = nil
      dropped.insert(path)
    }
    if !dropped.isEmpty { onChange?(dropped) }
  }

  func enqueue(_ folders: [FileItem], owner: UUID, kind: Kind) {
    var started = Set<String>()
    for item in folders {
      if let job = jobs[item.id] {
        job.owners.insert(owner)
        continue
      }
      jobs[item.id] = Job(
        url: item.url, mtime: item.modified, kind: kind, budget: budget(for: kind), owner: owner)
      // Properties go first: the user is looking at exactly that number.
      if kind == .properties { queue.insert(item.id, at: 0) } else { queue.append(item.id) }
      started.insert(item.id)
    }
    guard !started.isEmpty else { return }
    onChange?(started)
    pump()
  }

}
