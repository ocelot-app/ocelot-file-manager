import Foundation

/// LRU pool of live DirectoryWatchers for expanded tree nodes. Hard cap: the
/// fd budget. Evicted paths lose their watcher silently and simply refresh on
/// next expand. Not thread-safe: use from one actor (the main actor in the app).
public final class TreeWatcherPool {
  public let capacity: Int
  private var watchers: [String: DirectoryWatcher] = [:]
  private var order: [String] = []  // least-recently-used first

  public init(capacity: Int = 64) {
    self.capacity = max(1, capacity)
  }

  public var liveCount: Int { watchers.count }

  public func isWatching(_ url: URL) -> Bool {
    watchers[url.standardizedFileURL.path] != nil
  }

  public enum ClaimResult: Equatable {
    /// Re-claiming a live path just marks it recently used.
    case alreadyWatching
    /// `evicted` is the least-recently-used path released to make room, if any.
    case claimed(evicted: String?)
    /// The directory could not be opened for watching.
    case failed
  }

  /// Claims a slot for `url`, creating the watcher. The victim is released
  /// BEFORE the new descriptor is opened so the pool never exceeds `capacity`.
  @discardableResult
  public func claim(_ url: URL, handler: @escaping @Sendable (DirectoryWatcher.Event) -> Void)
    -> ClaimResult
  {
    let path = url.standardizedFileURL.path
    if watchers[path] != nil {
      touch(path)
      return .alreadyWatching
    }
    var evicted: String?
    if watchers.count >= capacity, let victim = order.first {
      release(path: victim)
      evicted = victim
    }
    guard let watcher = DirectoryWatcher(url: url, handler: handler) else { return .failed }
    watchers[path] = watcher
    order.append(path)
    return .claimed(evicted: evicted)
  }

  public func release(_ url: URL) {
    release(path: url.standardizedFileURL.path)
  }

  /// Lets go of every watch at or below `url`: a volume about to be ejected
  /// must not be held by the sidebar's watchers.
  public func release(atOrBelow url: URL) {
    let root = url.standardizedFileURL.path
    for path in order where FSIdentity.path(path, isInside: root) { release(path: path) }
  }

  public func releaseAll() {
    for path in order { watchers[path]?.cancel() }
    watchers.removeAll()
    order.removeAll()
  }

  private func release(path: String) {
    watchers[path]?.cancel()
    watchers[path] = nil
    order.removeAll { $0 == path }
  }

  private func touch(_ path: String) {
    order.removeAll { $0 == path }
    order.append(path)
  }
}
