import Foundation

/// What a folder's watch reports to the panes showing it.
@MainActor
protocol NetworkRefreshSubscriber: AnyObject {
  /// Live and on screen: worth a check. A hidden window or a background tab is not.
  var wantsNetworkChecks: Bool { get }
  /// The folder the user is looking at (active pane, key window): checked often.
  var isNetworkFocused: Bool { get }
  /// The server announced a change inside the folder.
  func networkFolderChanged()
  /// The folder itself was renamed, deleted or became unreachable.
  func networkFolderLost()
  /// A check found the folder changed (or it is time for a full listing).
  /// False when it cannot list now (an operation runs, a name is being
  /// typed): the change then still counts as new at the next check.
  func refreshFromNetworkCheck() async -> Bool
}

/// Keeps folders on network volumes and servers fresh: ONE watch per folder, however many panes show
/// it — on SMB every watch takes a CHANGE_NOTIFY slot from a budget the whole
/// login session shares with every other app. Each folder gets, by its policy, a
/// kqueue watch (SMB) plus a slow safety check, or checks: often for the
/// folder the user is looking at, less often for the others. A check is one
/// small request (a stat, an ETag); the listing is read only when that
/// stamp moved. Checks skip while no subscriber wants them (hidden window,
/// background tab).
@MainActor
final class NetworkRefresher {
  static let shared = NetworkRefresher()

  typealias StampSource = @Sendable (URL) async -> String?

  /// Injectable for tests: the policy of a folder, how a watch descriptor is
  /// opened, how a folder on a mounted volume is stamped, the timing.
  struct Hooks {
    var policy: @MainActor (URL) -> NetworkWatchPolicy = { url in
      NetworkWatchPolicy.for(
        fileSystemType: MountTable.shared.networkMount(for: url)?.fileSystemType)
    }
    var openWatch: @Sendable (String) async -> Int32? = { await NetworkWatchOpener.open($0) }
    var folderStamp: StampSource = { await NetworkWatchOpener.folderStamp($0) }
    var timing = NetworkCheckTiming.standard
  }

  private final class Weak {
    weak var subscriber: (any NetworkRefreshSubscriber)?
    init(_ subscriber: any NetworkRefreshSubscriber) { self.subscriber = subscriber }
  }

  /// One watched folder. Invariant: present in `folders` exactly while it has subscribers.
  @MainActor
  private final class Folder {
    let url: URL
    let policy: NetworkWatchPolicy
    let stamp: StampSource
    var subscribers: [ObjectIdentifier: Weak] = [:]
    var watcher: DirectoryWatcher?
    var checkTask: Task<Void, Never>?
    var openTask: Task<Void, Never>?
    var lastStamp: String?
    var lastListing: ContinuousClock.Instant?
    /// The last check got a stamp: checks are cheap and may run often.
    var hasCheapStamp = true

    init(url: URL, policy: NetworkWatchPolicy, stamp: @escaping StampSource) {
      self.url = url
      self.policy = policy
      self.stamp = stamp
    }

    var live: [any NetworkRefreshSubscriber] { subscribers.values.compactMap(\.subscriber) }

    func interval(_ timing: NetworkCheckTiming) -> Duration {
      timing.interval(
        focused: live.contains { $0.isNetworkFocused }, watching: watcher != nil,
        cheapStamp: hasCheapStamp)
    }

    func retire() {
      checkTask?.cancel()
      openTask?.cancel()
      watcher?.cancel()
      watcher = nil
    }
  }

  private let hooks: Hooks
  private var folders: [String: Folder] = [:]
  private var folderOfSubscriber: [ObjectIdentifier: String] = [:]

  init(hooks: Hooks = Hooks()) {
    self.hooks = hooks
  }

  /// Folders on disk by their standardized path, server folders by their URL.
  static func key(_ url: URL) -> String {
    url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
  }

  // MARK: Subscriptions

  /// `subscriber` now shows `url`; a previous folder of it is left. Idempotent.
  /// `stamp`: how the location is stamped (a provider's); nil = a stat of the folder.
  func subscribe(_ subscriber: any NetworkRefreshSubscriber, to url: URL, stamp: StampSource? = nil)
  {
    let key = Self.key(url)
    let id = ObjectIdentifier(subscriber)
    if folderOfSubscriber[id] == key { return }
    unsubscribe(subscriber)
    folderOfSubscriber[id] = key
    if let folder = folders[key] {
      folder.subscribers[id] = Weak(subscriber)
      return
    }
    let folder = Folder(
      url: url.isFileURL ? url.standardizedFileURL : url, policy: hooks.policy(url),
      stamp: stamp ?? hooks.folderStamp)
    folder.subscribers[id] = Weak(subscriber)
    folders[key] = folder
    if folder.policy.usesNotifications, url.isFileURL { openWatch(for: folder, key: key) }
    startChecks(for: folder, key: key)
  }

  func unsubscribe(_ subscriber: any NetworkRefreshSubscriber) {
    let id = ObjectIdentifier(subscriber)
    guard let key = folderOfSubscriber.removeValue(forKey: id), let folder = folders[key] else {
      return
    }
    folder.subscribers[id] = nil
    folder.subscribers = folder.subscribers.filter { $0.value.subscriber != nil }
    if folder.subscribers.isEmpty {
      folder.retire()
      folders[key] = nil
    }
  }

  /// Focus moved (another pane, another window): every folder starts its
  /// wait afresh with its new interval, so a folder just looked at is
  /// checked within the short interval rather than after the long one.
  func attentionChanged() {
    for (key, folder) in folders {
      folder.checkTask?.cancel()
      startChecks(for: folder, key: key)
    }
  }

  /// Folders watched now, and how many of them hold a kqueue watch (tests, QA).
  var watchedFolderCount: Int { folders.count }
  var notificationWatchCount: Int { folders.values.filter { $0.watcher != nil }.count }
  func subscriberCount(for url: URL) -> Int { folders[Self.key(url)]?.live.count ?? 0 }

  // MARK: Watch

  private func openWatch(for folder: Folder, key: String) {
    let path = folder.url.path
    let open = hooks.openWatch
    folder.openTask = Task { [weak self, weak folder] in
      guard let fd = await open(path) else { return }
      // The folder was left (released, or replaced by a new subscription)
      // while opening: the descriptor is closed on every such path, or it
      // would leak and hold the share's vnode open.
      guard let self, let folder, !Task.isCancelled, self.folders[key] === folder else {
        close(fd)
        return
      }
      folder.watcher = DirectoryWatcher(descriptor: fd, url: folder.url) { [weak self] event in
        Task { @MainActor [weak self] in self?.handle(event, key: key) }
      }
    }
  }

  private func handle(_ event: DirectoryWatcher.Event, key: String) {
    guard let folder = folders[key] else { return }
    if event.affectsDirectoryItself {
      // The descriptor is dead now: drop it, check like a poll, let the panes find out why.
      folder.watcher?.cancel()
      folder.watcher = nil
      for pane in folder.live { pane.networkFolderLost() }
      return
    }
    for pane in folder.live where pane.wantsNetworkChecks { pane.networkFolderChanged() }
  }

  // MARK: Checks

  private func startChecks(for folder: Folder, key: String) {
    let timing = hooks.timing
    folder.checkTask = Task { [weak self, weak folder] in
      while !Task.isCancelled {
        guard let interval = folder?.interval(timing) else { return }
        try? await Task.sleep(for: interval)
        guard !Task.isCancelled, let self, let folder, self.folders[key] === folder else { return }
        await self.check(folder)
      }
    }
  }

  /// One check: a stamp of the folder; the listing only when the stamp moved
  /// or a full listing is due. A folder nobody looks at is not checked.
  private func check(_ folder: Folder) async {
    let wanting = folder.live.filter(\.wantsNetworkChecks)
    guard !wanting.isEmpty else { return }
    let current = await folder.stamp(folder.url)
    folder.hasCheapStamp = current != nil
    let now = ContinuousClock.now
    let since = folder.lastListing.map { now - $0 }
    guard
      folder.policy.needsListing(stamp: current, previous: folder.lastStamp, sinceListing: since)
    else { return }
    var everyoneListed = true
    for subscriber in wanting {
      if await !subscriber.refreshFromNetworkCheck() { everyoneListed = false }
    }
    guard everyoneListed else { return }
    folder.lastStamp = current
    folder.lastListing = now
  }
}
