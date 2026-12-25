import Foundation

/// Watches the folders of the files plugin columns name in `refreshWhenChanged`
/// and reports which columns went stale. The plugin is never
/// called for it: the host only drops cached values and the panes re-ask.
///
/// One watcher per watched folder, shared by every column naming a file in
/// it; at most `capacity` folders (one descriptor each), least recently used
/// first out. A folder's file is watched through the folder: tools replace
/// files by renaming a new one over them (git writes `index.lock`, then moves
/// it), which a watcher on the old file would miss after the first time.
@MainActor
final class ColumnRefreshWatchers {
  /// Descriptors are a budget shared with the panes' and the tree's watchers.
  static let capacity = 16
  /// Resolutions remembered, so a folder listed again is not searched again.
  static let resolvedCapacity = 256

  private final class Watched {
    let watcher: DirectoryWatcher
    var columns: Set<ColumnID>
    /// The `folder|column` resolutions that led here: evicting this folder
    /// forgets them, so listing that folder again watches it again.
    var resolvedKeys: Set<String>
    var lastUse: UInt64
    var debounce: Task<Void, Never>?
    init(watcher: DirectoryWatcher, columns: Set<ColumnID>, resolvedKey: String, lastUse: UInt64) {
      self.watcher = watcher
      self.columns = columns
      self.resolvedKeys = [resolvedKey]
      self.lastUse = lastUse
    }
  }

  /// Called with the columns whose watched files changed.
  var onStale: ((Set<ColumnID>) -> Void)?
  private var watched: [String: Watched] = [:]
  /// `folder|column` pairs already resolved, in order of use (oldest first).
  private var resolved: [String] = []
  private var useCounter: UInt64 = 0
  /// The mounted volumes, so nothing is looked up on a network one; tests name their own.
  var mounts: @Sendable () -> MountTable = { MountTable.shared.snapshot }

  var watchedFolders: [String] { watched.keys.sorted() }
  var watchedColumns: Set<ColumnID> { watched.values.reduce(into: []) { $0.formUnion($1.columns) } }

  /// Starts watching what `column`'s triggers resolve to from `folder`.
  /// The lookup stats the disk, so it runs detached; never on a network volume.
  func watch(_ column: ColumnID, triggers: [String], from folder: String) {
    guard !triggers.isEmpty else { return }
    let key = folder + "|" + column.rawValue
    if let index = resolved.firstIndex(of: key) {
      resolved.remove(at: index)
      resolved.append(key)
      return
    }
    resolved.append(key)
    if resolved.count > Self.resolvedCapacity {
      resolved.removeFirst(resolved.count - Self.resolvedCapacity)
    }
    let mounts = self.mounts
    Task { [weak self] in
      let folders = await Task.detached(priority: .utility) { () -> [String] in
        guard let base = Self.realFolder(folder, mounts: mounts()) else { return [] }
        return triggers.compactMap {
          RefreshTrigger.resolve($0, from: base)?.deletingLastPathComponent().path
        }
      }.value
      // The plugin may have been disabled while the lookup ran (`forget`
      // dropped the key): a late result must not start a watch for it.
      guard let self, self.resolved.contains(key) else { return }
      for watchedFolder in Set(folders) { self.add(column, watching: watchedFolder, for: key) }
    }
  }

  /// Where the lookup starts: the folder's real place, as git looks. From the
  /// path of a symbolic link it would search around the link and miss the
  /// repository, or find another one. Nil on a network volume, also behind a
  /// link, and for a folder that is not there.
  nonisolated private static func realFolder(_ folder: String, mounts: MountTable) -> URL? {
    let real = PathResolver.resolve(folder, mounts: mounts)
    guard !real.reachesNetwork, real.failure == nil else { return nil }
    return URL(fileURLWithPath: real.path, isDirectory: true)
  }

  /// A plugin was disabled or reloaded: its columns stop being watched.
  func forget(_ columns: Set<ColumnID>) {
    for (path, entry) in watched {
      entry.columns.subtract(columns)
      if entry.columns.isEmpty { remove(path) }
    }
    resolved.removeAll { key in columns.contains { key.hasSuffix("|" + $0.rawValue) } }
  }

  func stopAll() {
    for path in Array(watched.keys) { remove(path) }
    resolved.removeAll()
  }

  private func add(_ column: ColumnID, watching folder: String, for key: String) {
    useCounter += 1
    if let entry = watched[folder] {
      entry.columns.insert(column)
      entry.resolvedKeys.insert(key)
      entry.lastUse = useCounter
      return
    }
    let url = URL(fileURLWithPath: folder, isDirectory: true)
    guard
      let watcher = DirectoryWatcher(
        url: url,
        handler: { [weak self] event in
          Task { @MainActor [weak self] in self?.changed(folder, gone: event.affectsDirectoryItself)
          }
        })
    else { return }
    watched[folder] = Watched(
      watcher: watcher, columns: [column], resolvedKey: key, lastUse: useCounter)
    evictIfOverCapacity()
  }

  /// Bursts (a commit touches several files) become one report after the debounce.
  private func changed(_ folder: String, gone: Bool) {
    guard let entry = watched[folder] else { return }
    let columns = entry.columns
    if gone {
      remove(folder)
      resolved.removeAll()  // the file may now resolve elsewhere
      onStale?(columns)
      return
    }
    entry.debounce?.cancel()
    entry.debounce = Task { [weak self] in
      try? await Task.sleep(for: DirectoryWatcher.debounce)
      guard !Task.isCancelled, let self, let current = self.watched[folder] else { return }
      self.onStale?(current.columns)
    }
  }

  private func evictIfOverCapacity() {
    while watched.count > Self.capacity,
      let oldest = watched.min(by: { $0.value.lastUse < $1.value.lastUse })
    {
      resolved.removeAll { oldest.value.resolvedKeys.contains($0) }
      remove(oldest.key)
    }
  }

  /// Tests: whether `folder|column` is remembered as resolved.
  func isResolved(_ column: ColumnID, from folder: String) -> Bool {
    resolved.contains(folder + "|" + column.rawValue)
  }

  private func remove(_ folder: String) {
    guard let entry = watched.removeValue(forKey: folder) else { return }
    entry.debounce?.cancel()
    entry.watcher.cancel()
  }
}
