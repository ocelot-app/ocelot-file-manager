import Foundation
import Observation

/// Loads only the subdirectories of a folder through the provider seam.
struct TreeLoader: Sendable {
  let registry: ProviderRegistry
  /// The "archives in the tree" setting, read at every listing; tests pass their own.
  let showsArchives: @Sendable () -> Bool

  init(
    registry: ProviderRegistry,
    showsArchives: @escaping @Sendable () -> Bool = { AppSettings.archivesInTree }
  ) {
    self.registry = registry
    self.showsArchives = showsArchives
  }

  /// Folders and links to folders, plus archives (and links to them) when the
  /// setting allows; hidden ones excluded.
  func subdirectories(of url: URL) async throws -> [FileItem] {
    let provider = try registry.require(url)
    let items = try await provider.list(url, includeHidden: false)
    let archivesToo = showsArchives()
    return
      items
      .uniquedByID()  // a node's children are a SwiftUI ForEach: one row per id
      .filter {
        $0.isNavigable || $0.isLinkToFolder || (archivesToo && ($0.isArchive || $0.isLinkToArchive))
      }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
}

/// One folder in the sidebar tree. Children load lazily on first expansion;
/// grandchildren are never preloaded. Links to folders expand like folders
/// (the tree shows what a link leads to); a link to its own folder or an
/// ancestor is a leaf.
@MainActor
@Observable
final class TreeNode: Identifiable {
  let id: String
  let url: URL
  let name: String
  let isLeaf: Bool

  var isExpanded = false {
    didSet {
      if isExpanded {
        if children == nil { startLoading() }
        watch()
      } else {
        pool.release(url)
        debounceTask?.cancel()
      }
    }
  }
  private(set) var children: [TreeNode]?
  private(set) var isLoading = false
  private(set) var hadError = false

  private let loader: TreeLoader
  private let pool: TreeWatcherPool
  private var loadTask: Task<[TreeNode], Never>?
  private var debounceTask: Task<Void, Never>?
  private var foldTask: Task<Void, Never>?
  /// Every (re)load bumps this; a load that finishes late must not overwrite a newer one.
  private var loadGeneration = 0

  /// `id` must be unique among siblings, so for a link it is the link's own
  /// path, not the target's: a link and its target in the same folder would
  /// otherwise share an id, and SwiftUI draws one of the rows twice.
  init(
    url: URL, id: String? = nil, name: String? = nil, isLeaf: Bool = false, loader: TreeLoader,
    pool: TreeWatcherPool
  ) {
    let standardized = url.standardizedFileURL
    self.id = id ?? standardized.path
    self.url = standardized
    self.name =
      name
      ?? (ArchiveURL.isArchiveURL(standardized)
        ? ArchiveURL.name(of: standardized) : standardized.lastPathComponent)
    self.isLeaf = isLeaf
    self.loader = loader
    self.pool = pool
  }

  /// A link that loops back to its own folder or an ancestor would expand forever.
  static func isLeaf(_ item: FileItem) -> Bool {
    item.link?.pointsToAncestor ?? false
  }

  /// How long one level of a fold waits for the list to apply it before the next.
  private static let foldStep = Duration.milliseconds(30)

  /// What the disclosure triangle does; expanding is immediate. SwiftUI's list
  /// traps when a row closes over expanded rows it never put on screen, so a
  /// branch folds from the inside out, one level per list update.
  func setExpanded(_ open: Bool) {
    stopFolding()
    guard !open else {
      isExpanded = true
      return
    }
    let levels = expandedLevelsInside()
    guard !levels.isEmpty else {
      isExpanded = false
      return
    }
    foldTask = Task { [weak self] in
      for level in levels {
        for node in level { node.isExpanded = false }
        try? await Task.sleep(for: Self.foldStep)
        guard !Task.isCancelled else { return }
      }
      self?.isExpanded = false
    }
  }

  private func stopFolding() {
    foldTask?.cancel()
    foldTask = nil
  }

  /// The expanded nodes below this one, by depth, deepest first. Every loaded
  /// node counts: a branch may have opened under a parent that was closing.
  private func expandedLevelsInside() -> [[TreeNode]] {
    var levels: [[TreeNode]] = []
    var depth = children ?? []
    while !depth.isEmpty {
      levels.append(depth.filter(\.isExpanded))
      depth = depth.flatMap { $0.children ?? [] }
    }
    return levels.filter { !$0.isEmpty }.reversed()
  }

  /// The node of a listed item: identified by the item's own path, leading
  /// where entering it leads (an alias → its original).
  static func node(for item: FileItem, loader: TreeLoader, pool: TreeWatcherPool) -> TreeNode {
    TreeNode(
      url: PaneModel.enterURL(for: item), id: item.id, name: item.name, isLeaf: isLeaf(item),
      loader: loader, pool: pool)
  }

  /// Claims a pool slot (LRU-capped). An evicted node just refreshes on next expand.
  private func watch() {
    // Network volumes: kqueue delivers nothing and open(2) may wait for the
    // server. The node simply re-lists on its next expansion. Archive
    // contents never change under us. A link may lead onto a share, and
    // finding that out lstats local components: off the main actor.
    guard !isLeaf, url.isFileURL, !MountTable.shared.isNetwork(url) else { return }
    let watched = url
    Task { [weak self] in
      let network = await Task.detached { MountTable.shared.isNetworkResolvingLinks(watched) }.value
      guard !network, let self, self.isExpanded else { return }
      self.pool.claim(watched) { [weak self] event in
        Task { @MainActor [weak self] in self?.handleWatchEvent(event) }
      }
    }
  }

  private func handleWatchEvent(_ event: DirectoryWatcher.Event) {
    if event.affectsDirectoryItself {
      pool.release(url)
      return
    }
    debounceTask?.cancel()
    debounceTask = Task { [weak self] in
      try? await Task.sleep(for: DirectoryWatcher.debounce)
      guard !Task.isCancelled, let self, self.isExpanded else { return }
      self.reloadChildrenPreservingExpansion()
    }
  }

  /// Re-lists children; keeps already-expanded child nodes (and their subtrees).
  private func reloadChildrenPreservingExpansion() {
    let previous = Dictionary(
      (children ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    loadTask?.cancel()
    loadTask = nil
    loadGeneration += 1
    let generation = loadGeneration
    isLoading = true
    Task { [loader, url] in
      do {
        let items = try await loader.subdirectories(of: url)
        guard generation == self.loadGeneration else { return }
        self.children = items.map { item in
          previous[item.id] ?? Self.node(for: item, loader: loader, pool: pool)
        }
        self.hadError = false
      } catch {
        guard generation == self.loadGeneration else { return }
        self.children = []
        self.hadError = true
      }
      self.isLoading = false
    }
  }

  /// Re-lists this node and every expanded descendant (a setting changed what
  /// the tree shows). Collapsed branches reload on their next expansion anyway.
  func refreshExpandedSubtree() {
    guard isExpanded else { return }
    let expandedChildren = (children ?? []).filter(\.isExpanded)
    reloadChildrenPreservingExpansion()  // keeps those child nodes (same ids)
    for child in expandedChildren { child.refreshExpandedSubtree() }
  }

  /// Depth-first lookup among LOADED nodes (collapsed branches are not searched).
  func find(id: String) -> TreeNode? {
    if self.id == id { return self }
    for child in children ?? [] {
      if let hit = child.find(id: id) { return hit }
    }
    return nil
  }

  /// Children, loading them first if needed.
  func loadedChildren() async -> [TreeNode] {
    if let children { return children }
    if isLeaf { return [] }
    return await startLoading().value
  }

  func reload() {
    loadTask?.cancel()
    loadTask = nil
    loadGeneration += 1
    children = nil
    hadError = false
    if isExpanded { startLoading() }
  }

  /// Expands the ancestor chain down to `target` and returns its node when found.
  /// Stops silently at hidden/protected folders (they are not in the tree).
  func reveal(_ target: URL) async -> TreeNode? {
    let wanted = Self.revealComponents(of: target)
    let mine = Self.revealComponents(of: url)
    guard wanted.count >= mine.count, Array(wanted.prefix(mine.count)) == mine else { return nil }
    if wanted.count == mine.count { return self }
    // A newer navigation cancelled this reveal: no further branch opens.
    guard !isLeaf, !Task.isCancelled else { return nil }
    setExpanded(true)
    let kids = await loadedChildren()
    guard !Task.isCancelled else { return nil }
    let next = wanted[mine.count]
    guard
      let child = kids.first(where: { $0.name == next })
        ?? kids.first(where: { $0.name.caseInsensitiveCompare(next) == .orderedSame })
    else { return nil }
    return await child.reveal(target)
  }

  /// Path components for matching nodes by name; an archive URL contributes
  /// its file's components, then the inner folders; a folder in iCloud Drive
  /// goes through iCloud Drive and the app's name, as the tree shows it.
  static func revealComponents(of url: URL) -> [String] {
    if let cloud = CloudDrive.segments(of: url) {
      return CloudDrive.drive.standardizedFileURL.pathComponents + cloud.dropFirst().map(\.title)
    }
    guard let location = ArchiveURL.location(of: url) else {
      return url.standardizedFileURL.pathComponents
    }
    return location.archiveFile.standardizedFileURL.pathComponents
      + location.innerPath.split(separator: "/").map(String.init)
  }

  @discardableResult
  private func startLoading() -> Task<[TreeNode], Never> {
    if let loadTask { return loadTask }
    isLoading = true
    loadGeneration += 1
    let generation = loadGeneration
    let task = Task { [loader, url, pool] () -> [TreeNode] in
      do {
        let items = try await loader.subdirectories(of: url)
        let nodes = items.map { Self.node(for: $0, loader: loader, pool: pool) }
        guard generation == self.loadGeneration else { return nodes }
        self.children = nodes
        self.hadError = false
        self.isLoading = false
        return nodes
      } catch {
        guard generation == self.loadGeneration else { return [] }
        // Protected folders under "/" are routine: silent leaf with a subtle badge.
        self.children = []
        self.hadError = true
        self.isLoading = false
        return []
      }
    }
    loadTask = task
    return task
  }
}
