import Foundation

/// What the search stream delivers: matches in batches (tagged with the engine
/// that found them), plus a scanned-entries counter so the UI can show that a
/// long walk is alive before the first hit.
public enum SearchEvent: Sendable, Equatable {
  case matches([FileItem], source: SearchMatchSource)
  case progress(scanned: Int)
  /// Only names were searched: the text index does not answer for this folder.
  case contentsUnavailable
}

/// Streams matches while a deep walk of a big tree is still running.
/// Breadth-first: the folder being searched is listed first, so hits next to
/// the user show up instantly even when the subtree has 300k files; batches
/// are flushed by count OR by time (a sparse match must not wait for 49 more).
/// Cancelling the consuming task stops the walk. Content queries go to
/// Spotlight; "Everything" runs both engines and merges their streams.
public struct SearchEngine: Sendable {
  public init() {}

  public func results(
    for query: SearchQuery, in root: URL, includeHidden: Bool,
    batchSize: Int = 50
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    if ArchiveURL.isArchiveURL(root) {
      return archiveResults(
        for: query, in: root, includeHidden: includeHidden, batchSize: batchSize)
    }
    switch query.plan {
    case .name:
      return nameResults(for: query, in: root, includeHidden: includeHidden, batchSize: batchSize)
    case .contents, .both(intersect: true):
      // Intersection: Spotlight finds the contents, its post-filter applies the name pattern.
      return SpotlightSearch.results(
        for: query, in: root, includeHidden: includeHidden, batchSize: batchSize)
    case .both(intersect: false):
      return mergedResults(for: query, in: root, includeHidden: includeHidden, batchSize: batchSize)
    }
  }

  private func nameResults(
    for query: SearchQuery, in root: URL, includeHidden: Bool,
    batchSize: Int
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task.detached(priority: .userInitiated) {
        do {
          try Self.walk(
            query: query, root: root, includeHidden: includeHidden, batchSize: batchSize,
            emit: { continuation.yield(.matches($0, source: .name)) },
            progress: { continuation.yield(.progress(scanned: $0)) })
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Union of the name walk and Spotlight. The walk's errors are the stream's
  /// errors; Spotlight failing (unindexed volume) degrades to names only and
  /// says so. Spotlight's progress is dropped (it would confuse the scanned count).
  private func mergedResults(
    for query: SearchQuery, in root: URL, includeHidden: Bool,
    batchSize: Int
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task.detached(priority: .userInitiated) {
        let names = nameResults(
          for: query, in: root, includeHidden: includeHidden, batchSize: batchSize)
        let contents = SpotlightSearch.results(
          for: query, in: root, includeHidden: includeHidden, batchSize: batchSize)
        do {
          try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
              for try await event in names { continuation.yield(event) }
            }
            group.addTask {
              do {
                for try await event in contents {
                  if case .matches = event { continuation.yield(event) }
                }
              } catch {
                // Names still answer; the pane says that contents did not.
                if !Task.isCancelled { continuation.yield(.contentsUnavailable) }
              }
            }
            try await group.waitForAll()
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Inside an archive the table of contents is already in memory: the search
  /// is a filter, instant for every format. Only names, sizes and dates —
  /// Spotlight does not index inside archives, so Contents is unavailable.
  private func archiveResults(
    for query: SearchQuery, in root: URL, includeHidden: Bool,
    batchSize: Int
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task.detached(priority: .userInitiated) {
        do {
          let matches = try Self.archiveMatches(
            query: query, root: root, includeHidden: includeHidden)
          for start in stride(from: 0, to: matches.count, by: max(1, batchSize)) {
            try Task.checkCancellation()
            continuation.yield(
              .matches(Array(matches[start..<min(start + batchSize, matches.count)]), source: .name)
            )
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public static func archiveMatches(
    query: SearchQuery, root: URL, includeHidden: Bool,
    cache: ArchiveIndexCache = .shared
  ) throws -> [FileItem] {
    guard case .name = query.plan else {
      throw FileSystemError.unsupported(
        String(localized: "Searching file contents is not available inside archives."))
    }
    guard let location = ArchiveURL.location(of: root) else {
      throw FileSystemError.noProvider(scheme: root.scheme ?? "")
    }
    let opened = try cache.open(location.archiveFile)
    let candidates =
      query.deep
      ? opened.index.subtree(of: location.innerPath) : (opened.index.list(location.innerPath) ?? [])
    let matcher = SearchMatcher(query: query)
    return
      candidates
      .map { ArchiveProvider.item(for: $0, in: location) }
      .filter { (includeHidden || !$0.isHidden) && matcher.matches($0) }
  }

  /// Opt-in part of the walk: an archive met in a folder is opened (cached)
  /// and its entries matched like files. Big archives are skipped: a tgz has
  /// to be read whole just to list it.
  private static func archiveMembers(
    of item: FileItem, query: SearchQuery, matcher: SearchMatcher,
    includeHidden: Bool
  ) -> [FileItem] {
    guard query.includeArchives, item.isArchive,
      (item.size ?? 0) <= SearchQuery.maxSearchedArchiveSize,
      let opened = try? ArchiveIndexCache.shared.open(item.url)
    else { return [] }
    let location = ArchiveURL.Location(archiveFile: item.url, innerPath: "")
    return opened.index.entries
      .map { ArchiveProvider.item(for: $0, in: location) }
      .filter { (includeHidden || !$0.isHidden) && matcher.matches($0) }
  }

  /// Longest a found item may sit in the batch before being emitted.
  public static let maxBatchLatency: TimeInterval = 0.1
  /// How often the scanned counter is reported.
  public static let progressInterval: TimeInterval = 0.25
  /// `Date()` per entry would cost more than the stat; the clock is read this often.
  static let clockStride = 64
  /// Processed queue entries are dropped in bulk at this count (removeFirst is O(n)).
  static let queueCompactionThreshold = 4_096

  /// Synchronous core (also used by tests). Packages and symlinked folders are
  /// never descended; hidden entries are skipped unless `includeHidden`.
  /// The root must be listable (its error propagates); unreadable subfolders
  /// are skipped silently.
  public static func walk(
    query: SearchQuery, root: URL, includeHidden: Bool, batchSize: Int,
    emit: ([FileItem]) -> Void, progress: ((Int) -> Void)? = nil
  ) throws {
    let matcher = SearchMatcher(query: query)
    // Tags are fetched per candidate ONLY when the tags filter is active.
    // `isVolume` keeps a deep walk on its volume (`descends(into:isVolume:)`).
    let keys =
      (query.tags.isEmpty ? DirectoryLoader.searchResourceKeys : DirectoryLoader.resourceKeys)
      + [.isVolumeKey]
    let keySet = Set(keys)
    var options: FileManager.DirectoryEnumerationOptions = []
    if !includeHidden { options.insert(.skipsHiddenFiles) }

    let context = WalkContext(
      query: query, matcher: matcher, keySet: keySet, includeHidden: includeHidden)
    // The batcher holds `emit` only while this call runs.
    try withoutActuallyEscaping(emit) { emit in
      var output = WalkOutput(batchSize: batchSize, emit: emit, progress: progress)
      var queue: [URL] = [root]
      var head = 0
      while head < queue.count {
        try Task.checkCancellation()
        let directory = queue[head]
        head += 1
        guard
          let entries = try listing(
            of: directory, isRoot: directory == root, keys: keys, options: options)
        else { continue }
        try scan(entries, in: directory, context: context, output: &output, queue: &queue)
        output.folderFinished()
        if head > queueCompactionThreshold {
          queue.removeFirst(head)
          head = 0
        }
        if !query.deep { break }
      }
      output.finish()
    }
  }

  /// What every folder of one walk is matched against.
  private struct WalkContext {
    let query: SearchQuery
    let matcher: SearchMatcher
    let keySet: Set<URLResourceKey>
    let includeHidden: Bool
  }

  /// One folder's entries: matches (and matching archive members) go to
  /// `output`, subfolders to `queue` on a deep walk.
  private static func scan(
    _ entries: [URL], in directory: URL, context: WalkContext, output: inout WalkOutput,
    queue: inout [URL]
  ) throws {
    let query = context.query
    for (index, entry) in entries.enumerated() {
      if (index + 1).isMultiple(of: Cooperative.cancellationStride) {
        try Task.checkCancellation()
      }
      output.scanned += 1
      guard let values = try? entry.resourceValues(forKeys: context.keySet) else { continue }
      // Results keep the path the user searched under (the link's, not the target's).
      let url = directory.appendingPathComponent(
        entry.lastPathComponent, isDirectory: values.isDirectory ?? false)
      let item = DirectoryLoader.item(url, values: values)
      if query.deep, descends(into: item, isVolume: values.isVolume == true) {
        queue.append(url)
      }
      if context.matcher.matches(item) { output.add(item) }
      for member in archiveMembers(
        of: item, query: query, matcher: context.matcher, includeHidden: context.includeHidden)
      {
        output.add(member)
      }
      if (index + 1).isMultiple(of: clockStride) { output.tick() }
    }
  }

  /// Links are listed but never descended (no loops, no duplicate hits); nor
  /// is another volume mounted inside the walk (as `find -x`): a search from
  /// `/` would otherwise walk every disk and every share, a dead one forever.
  static func descends(into item: FileItem, isVolume: Bool) -> Bool {
    item.isDirectory && !item.isPackage && !item.isSymlink && !isVolume
  }

  /// The root must be listable (its error propagates; a root entered through a
  /// link is enumerated at its target); an unreadable subfolder is nil.
  private static func listing(
    of directory: URL, isRoot: Bool, keys: [URLResourceKey],
    options: FileManager.DirectoryEnumerationOptions
  ) throws -> [URL]? {
    if isRoot {
      return try FileManager.default.contentsOfDirectory(
        at: DirectoryLoader.enumerable(directory),
        includingPropertiesForKeys: keys, options: options)
    }
    return try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: keys, options: options)
  }

  /// Batches hits: a full batch goes out at once, a partial one after
  /// `maxBatchLatency`; progress is reported every `progressInterval`.
  private struct WalkOutput {
    let batchSize: Int
    let emit: ([FileItem]) -> Void
    let progress: ((Int) -> Void)?
    var scanned = 0
    private var batch: [FileItem] = []
    private var lastEmit = Date()
    private var lastProgress = Date()

    init(batchSize: Int, emit: @escaping ([FileItem]) -> Void, progress: ((Int) -> Void)?) {
      self.batchSize = batchSize
      self.emit = emit
      self.progress = progress
    }

    mutating func add(_ item: FileItem) {
      batch.append(item)
      if batch.count >= batchSize { flush() }
    }

    /// Called every `clockStride` entries: the clock is read that rarely.
    mutating func tick() {
      let now = Date()
      if !batch.isEmpty, now.timeIntervalSince(lastEmit) >= SearchEngine.maxBatchLatency { flush() }
      if let progress, now.timeIntervalSince(lastProgress) >= SearchEngine.progressInterval {
        progress(scanned)
        lastProgress = now
      }
    }

    /// A folder finished: whatever it contributed is shown now, not after the next one.
    mutating func folderFinished() {
      if !batch.isEmpty, Date().timeIntervalSince(lastEmit) >= SearchEngine.maxBatchLatency {
        flush()
      }
    }

    mutating func finish() {
      flush()
      progress?(scanned)
    }

    private mutating func flush() {
      if !batch.isEmpty {
        emit(batch)
        batch.removeAll(keepingCapacity: true)
      }
      lastEmit = Date()
    }
  }
}
