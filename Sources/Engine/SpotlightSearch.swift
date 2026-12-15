import Foundation

/// Search inside documents through Spotlight (`NSMetadataQuery`, Foundation).
/// Ocelot keeps no index of its own: the system one already covers text,
/// PDFs, mail, source files. Limits: only indexed volumes (no network shares,
/// Spotlight-excluded folders yield nothing) and no regex. Results are
/// delivered as the same `SearchEvent` stream as the name walk, so the pane
/// does not care which engine answered.
public enum SpotlightSearch {
  public enum SpotlightError: Error, LocalizedError, Equatable {
    case unavailable
    case timedOut
    public var errorDescription: String? {
      switch self {
      case .unavailable: return String(localized: "Spotlight is not available for this location.")
      case .timedOut:
        return String(localized: "Spotlight did not answer in time. The folder may not be indexed.")
      }
    }
  }

  /// Gathering that never finishes (unindexed volume) is cut here.
  public static let gatheringTimeout: TimeInterval = 30

  /// `kMDItemTextContent` match: wildcards switch to LIKE, plain text to CONTAINS,
  /// both case- and diacritic-insensitive like the name search.
  public static func predicate(for query: SearchQuery) -> NSPredicate {
    let text = query.contentText
    if text.contains(where: { $0 == "*" || $0 == "?" }) {
      return NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemTextContentKey, text)
    }
    return NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemTextContentKey, text)
  }

  /// Post-filter applied to every Spotlight hit: scope (this folder vs subtree),
  /// hidden files, the non-text filters (kind, date, size, tags), and — for an
  /// intersection query (`name:… content:…`) — the name pattern. Pure, unit-tested.
  public static func accepts(_ item: FileItem, root: URL, query: SearchQuery, includeHidden: Bool)
    -> Bool
  {
    accepts(
      item, root: root, query: query, includeHidden: includeHidden,
      matcher: postFilterMatcher(for: query))
  }

  /// The matcher compiles a regex and a date range: build it once per search,
  /// not once per hit (`Runner` keeps one; the overload above serves tests).
  public static func postFilterMatcher(for query: SearchQuery) -> SearchMatcher {
    let namePattern: String
    if case .both(intersect: true) = query.plan {
      namePattern = query.namePattern
    } else {
      namePattern = ""
    }
    return SearchMatcher(query: query, namePattern: namePattern)
  }

  public static func accepts(
    _ item: FileItem, root: URL, query: SearchQuery, includeHidden: Bool,
    matcher: SearchMatcher
  ) -> Bool {
    if !includeHidden && item.isHidden { return false }
    let rootPath = root.standardizedFileURL.path
    let parent = item.url.deletingLastPathComponent().standardizedFileURL.path
    if !query.deep && parent != rootPath { return false }
    if query.deep && !FSIdentity.path(parent, isInside: rootPath) { return false }
    return matcher.matches(item)
  }

  /// What a Spotlight hit counts as: contents only, or both for an intersection.
  public static func source(for query: SearchQuery) -> SearchMatchSource {
    if case .both(intersect: true) = query.plan { return .both }
    return .contents
  }

  public static func results(
    for query: SearchQuery, in root: URL, includeHidden: Bool,
    batchSize: Int
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    AsyncThrowingStream { continuation in
      let runner = Runner(
        query: query, predicate: predicate(for: query), root: root, includeHidden: includeHidden,
        batchSize: batchSize, continuation: continuation)
      runner.start()
      continuation.onTermination = { _ in runner.stop() }
    }
  }

  /// Every file under `root` carrying `tag` (the sidebar's Tags group), any depth.
  /// Colour tags match in any letter case, like everywhere else.
  public static func tagged(
    _ tag: String, in root: URL, includeHidden: Bool,
    batchSize: Int = 200
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    matching(
      NSPredicate(format: "%K ==[c] %@", "kMDItemUserTags", tag), in: root,
      includeHidden: includeHidden, batchSize: batchSize)
  }

  /// Every file under `root` that Spotlight matches with `predicate`, any depth.
  public static func matching(
    _ predicate: NSPredicate, in root: URL, includeHidden: Bool,
    batchSize: Int = 200
  ) -> AsyncThrowingStream<SearchEvent, Error> {
    var query = SearchQuery(text: "")
    query.deep = true
    return AsyncThrowingStream { continuation in
      let runner = Runner(
        query: query, predicate: predicate, root: root, includeHidden: includeHidden,
        batchSize: batchSize, continuation: continuation)
      runner.start()
      continuation.onTermination = { _ in runner.stop() }
    }
  }

  /// Owns one NSMetadataQuery. Notifications arrive on a private serial queue,
  /// so result processing (stat per hit) never touches the main thread; only
  /// `start()`/`stop()` hop to main, which NSMetadataQuery expects.
  private final class Runner: @unchecked Sendable {
    private let query: SearchQuery
    private let predicate: NSPredicate
    private let root: URL
    private let includeHidden: Bool
    private let batchSize: Int
    private let continuation: AsyncThrowingStream<SearchEvent, Error>.Continuation
    private let source: SearchMatchSource
    private let matcher: SearchMatcher
    private let metadata = NSMetadataQuery()
    private let queue: OperationQueue = {
      let q = OperationQueue()
      q.maxConcurrentOperationCount = 1
      q.name = "dev.ocelot.spotlight"
      return q
    }()
    /// Guards `finished` and `observers`: `finish` runs on the query's queue,
    /// the main queue or the timeout's, and only one of them may tear down.
    private let lock = NSLock()
    private var finished = false
    private var observers: [NSObjectProtocol] = []
    /// Read and written on `queue` only (serial), where every drain runs.
    private var seen = 0

    init(
      query: SearchQuery, predicate: NSPredicate, root: URL, includeHidden: Bool, batchSize: Int,
      continuation: AsyncThrowingStream<SearchEvent, Error>.Continuation
    ) {
      self.query = query
      self.predicate = predicate
      self.root = root.standardizedFileURL
      self.includeHidden = includeHidden
      self.batchSize = max(1, batchSize)
      self.continuation = continuation
      self.source = SpotlightSearch.source(for: query)
      self.matcher = SpotlightSearch.postFilterMatcher(for: query)
    }

    func start() {
      metadata.predicate = predicate
      metadata.searchScopes = [root]
      metadata.operationQueue = queue
      metadata.sortDescriptors = []
      let center = NotificationCenter.default
      let added = [
        center.addObserver(
          forName: .NSMetadataQueryGatheringProgress, object: metadata, queue: queue
        ) { [weak self] _ in self?.drain(final: false) },
        center.addObserver(
          forName: .NSMetadataQueryDidFinishGathering, object: metadata, queue: queue
        ) { [weak self] _ in self?.drain(final: true) },
      ]
      lock.lock()
      let stoppedAlready = finished
      if !stoppedAlready { observers = added }
      lock.unlock()
      guard !stoppedAlready else {  // stopped before it started: nothing to keep
        for observer in added { center.removeObserver(observer) }
        return
      }
      DispatchQueue.main.async { [self] in
        if !metadata.start() { finish(throwing: SpotlightError.unavailable) }
      }
      DispatchQueue.global(qos: .utility).asyncAfter(
        deadline: .now() + SpotlightSearch.gatheringTimeout
      ) { [weak self] in
        self?.finish(throwing: SpotlightError.timedOut)
      }
    }

    func stop() { finish(throwing: nil, silently: true) }

    private func drain(final: Bool) {
      lock.lock()
      let alreadyDone = finished
      lock.unlock()
      guard !alreadyDone else { return }

      metadata.disableUpdates()
      let count = metadata.resultCount
      var paths: [String] = []
      if count > seen {
        paths.reserveCapacity(count - seen)
        for index in seen..<count {
          if let item = metadata.result(at: index) as? NSMetadataItem,
            let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
          {
            paths.append(path)
          }
        }
        seen = count
      }
      metadata.enableUpdates()

      let keys =
        query.tags.isEmpty ? DirectoryLoader.searchResourceKeys : DirectoryLoader.resourceKeys
      let keySet = Set(keys)
      var batch: [FileItem] = []
      for path in paths {
        let url = URL(fileURLWithPath: path)
        // vanished since indexing
        guard let values = try? url.resourceValues(forKeys: keySet) else { continue }
        var item = DirectoryLoader.item(url, values: values)
        if let tags = values.tagNames, !tags.isEmpty { item = item.withTags(tags) }
        guard
          SpotlightSearch.accepts(
            item, root: root, query: query, includeHidden: includeHidden, matcher: matcher)
        else { continue }
        batch.append(item)
        if batch.count >= batchSize {
          continuation.yield(.matches(batch, source: source))
          batch.removeAll(keepingCapacity: true)
        }
      }
      if !batch.isEmpty { continuation.yield(.matches(batch, source: source)) }
      continuation.yield(.progress(scanned: count))
      if final { finish(throwing: nil) }
    }

    /// Exactly one terminal transition; `silently` = the consumer went away.
    private func finish(throwing error: Error?, silently: Bool = false) {
      lock.lock()
      if finished {
        lock.unlock()
        return
      }
      finished = true
      let observers = self.observers
      self.observers = []
      lock.unlock()
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      let metadata = self.metadata
      DispatchQueue.main.async { metadata.stop() }
      if silently { return }
      if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
  }
}
