import Foundation

/// The mutation gate and loading a folder's listing.
extension PaneModel {
  /// Why a folder could not be listed; the pane shows `message` in its place.
  enum LoadError: Equatable {
    case noPermission
    case notFound
    case noProvider(String)
    /// A network volume did not answer within NetworkIO's budget.
    case serverNotResponding
    /// A file server listed as a place wants a name and password.
    case signInRequired(guest: NetworkGuestAccess, rejected: Bool, canUseAppleAccount: Bool)
    case other(String)

    var message: String {
      switch self {
      case .noPermission: return String(localized: "No permission to access this folder.")
      case .notFound: return String(localized: "This folder no longer exists.")
      case .noProvider(let scheme):
        return String(localized: "No provider for “\(NameDirection.isolated(scheme))” locations.")
      case .serverNotResponding:
        return String(
          localized:
            "The server isn’t responding. Check the connection, retry, or disconnect the volume.")
      case .signInRequired(let guest, let rejected, let canUseAppleAccount):
        return NetworkServerError.signInRequired(
          guest: guest, rejected: rejected, canUseAppleAccount: canUseAppleAccount
        )
        .localizedDescription
      case .other(let text): return text
      }
    }
  }

  // MARK: Mutation gate

  /// Nothing changes files here, and no copy or move runs anywhere in the app.
  var canStartMutation: Bool { !isMutating && !operations.isRunning }

  /// Serializes mutations (no re-entrancy) and routes errors to the alert.
  /// A second mutation while one runs is refused audibly, never dropped silently.
  func performMutation(title: String, _ body: @escaping () async throws -> Void) async {
    guard !isMutating else {
      FeedbackService.beep()
      alertMessage = String(
        localized:
          "\(title) did not start: another operation is still running. Try again when it finishes.")
      return
    }
    isMutating = true
    defer { isMutating = false }
    do {
      try await body()
    } catch {
      alertMessage = String(localized: "\(title) failed: \(ErrorText.message(for: error))")
      await reloadAndWait()
    }
    // whatever happened, this folder's size may have moved, and the disk's free space
    if currentURL.isFileURL { folderSizes?.invalidate([currentURL]) }
    NotificationCenter.default.post(name: AppLifecycle.diskSpaceMayHaveChanged, object: nil)
  }

  // MARK: Loading

  @discardableResult
  func load(silent: Bool = false) -> Task<Void, Never> {
    guard !isRetired else { return Task {} }
    loadGeneration += 1
    let generation = loadGeneration
    let url = currentURL
    let hidden = includeHidden
    // The mount table (cached 2 s) decides watcher vs polling and the timeout path.
    // A path entered through a symlink may lead onto a share: that check lstats
    // local components, so it runs with the listing, off the main actor.
    let volumeProbe = Self.archiveFolder(of: url) ?? url

    guard let provider = providers.resolve(url) else {
      rawItems = []
      items = []
      isLoading = false
      loadError = .noProvider(url.scheme ?? "file")
      return Task {}
    }

    if !silent {
      isLoading = true
      loadError = nil
    }
    startSlowTimer(generation: generation)

    tagBackfillTask?.cancel()
    return Task { [weak self] in
      // The folder's own columns decide what the listing reads, so its view comes first.
      await self?.applyFolderViewIfNeeded(for: url, generation: generation)
      guard let options = self?.listingOptions else { return }
      self?.lastListingOptions = options
      // A server is network by definition; its provider says so.
      let network =
        url.isFileURL
        ? await Task.detached { MountTable.shared.isNetworkResolvingLinks(volumeProbe) }.value
        : provider.isRemote
      if let self, generation == self.loadGeneration {
        self.isNetworkVolume = network
      }
      do {
        let result = try await provider.listing(url, includeHidden: hidden, options: options)
        // Stats are syscalls that wait for the volume's server: never on the main actor.
        let stats = await Self.stats(for: url, network: network, provider: provider)
        await self?.listingLoaded(
          result, stats: stats, url: url, network: network, silent: silent, generation: generation)
      } catch {
        self?.listingFailed(error, generation: generation)
      }
    }
  }

  private func listingLoaded(
    _ result: DirectoryLoader.Listing, stats: FSAccess.DirectoryStats, url: URL, network: Bool,
    silent: Bool, generation: Int
  ) async {
    guard generation == loadGeneration else { return }
    let listing = await Task.detached(priority: .userInitiated) { result.items.uniquedByID() }.value
    guard generation == loadGeneration else { return }
    if listing.count < result.items.count, !url.isFileURL {
      noteSameLookingNames(result.items.count - listing.count, in: url)
    }
    clearSlow()
    isVolumeRoot = stats.isVolumeRoot
    freeSpace = stats.availableCapacity
    totalSpace = stats.totalCapacity
    if silent { loadError = nil }
    if result.tagsDeferred { backfillTags(listing, generation: generation) }
    let spec = sortSpec
    let knownSizes = folderSizesForSorting(listing)
    // A folder sorted by a plugin column keeps that order across reloads,
    // with the values cached so far; the fresh values re-sort when they land.
    let pluginSort = self.pluginSort
    let snapshot = pluginSort.flatMap { pluginColumnValues[$0.column] } ?? [:]
    let sorted = await Task.detached(priority: .userInitiated) {
      Self.sorted(
        listing, by: spec, folderSizes: knownSizes, pluginSort: pluginSort, values: snapshot)
    }.value
    guard generation == loadGeneration else { return }
    applyListing(listing, sorted: sorted, stats: stats)
    relocationStreak = 0
    isLoading = false
    folderSizesListingLoaded(listing)
    if isLive {
      if network {
        startWatching()
      } else if watcher == nil || watcher?.url != url {
        startWatching()
      }
    }
    refreshPluginColumns()
  }

  private func listingFailed(_ error: Error, generation: Int) {
    guard generation == loadGeneration else { return }
    clearSlow()
    applyListing([], sorted: [], stats: FSAccess.DirectoryStats())
    loadError = Self.classify(error)
    isLoading = false
    if case .notFound = loadError { relocate() }
  }

  private func applyListing(
    _ listing: [FileItem], sorted: [FileItem], stats: FSAccess.DirectoryStats
  ) {
    resortGeneration &+= 1  // a re-sort started before this load must not overwrite it
    directoryWritable = stats.isWritable
    refreshNetworkConnection()
    rawItems = listing
    attachment?.listingChanged(in: self)
    guard !showsSearchResults else { return }
    let visible = visibleItems(sorted)
    if visible != items { items = visible }  // .DS_Store churn must not re-render
    // What a filter hides is not selected: the status bar and the commands
    // count only items the user can see.
    let shown = Set(visible.map(\.id))
    let kept = selection.filter { shown.contains($0) }
    if kept != selection {
      suppressActivation = true
      selection = kept
      suppressActivation = false
    }
  }

  /// Writable/root/capacity probes, off the main actor; with a timeout on network volumes.
  /// A server answers for itself; inside an archive nothing is writable.
  private nonisolated static func stats(
    for url: URL, network: Bool, provider: any FileSystemProvider
  ) async -> FSAccess.DirectoryStats {
    if !url.isFileURL {
      return (try? await provider.directoryStats(url)) ?? FSAccess.DirectoryStats()
    }
    if network {
      return
        (try? await NetworkIO.run(timeout: NetworkIO.statTimeout, path: url.path) {
          FSAccess.directoryStats(url)
        })
        ?? FSAccess.DirectoryStats()
    }
    return FSAccess.directoryStats(url)
  }

  /// Flags the pane as waiting on a slow server once a load outlasts `slowThreshold`.
  private func startSlowTimer(generation: Int) {
    slowTask?.cancel()
    slowTask = Task { [weak self] in
      try? await Task.sleep(for: Self.slowThreshold)
      guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
      self.isSlowVolume = true
    }
  }

  private func clearSlow() {
    slowTask?.cancel()
    slowTask = nil
    if isSlowVolume { isSlowVolume = false }
  }

  /// Big folders: tags are read after the first paint, off the main actor, and
  /// merged only when some item actually has tags (no churn otherwise).
  private func backfillTags(_ listing: [FileItem], generation: Int) {
    tagBackfillTask = Task(priority: .utility) { [weak self] in
      let tagged = await Task.detached(priority: .utility) {
        try? DirectoryLoader.taggedItems(in: listing)
      }.value
      guard let self, generation == self.loadGeneration, let tagged, !tagged.isEmpty,
        !Task.isCancelled
      else { return }
      let byID = Dictionary(uniqueKeysWithValues: tagged.map { ($0.id, $0) })
      self.rawItems = self.rawItems.map { byID[$0.id] ?? $0 }
      if !self.showsSearchResults { self.resort() }
    }
  }

  private static func classify(_ error: Error) -> LoadError {
    if let fsError = error as? FileSystemError, case .timedOut = fsError {
      return .serverNotResponding
    }
    if let archiveError = error as? ArchiveReadError {
      return .other(Self.message(for: archiveError))
    }
    if let serverError = error as? NetworkServerError {
      if case .signInRequired(let guest, let rejected, let canUseAppleAccount) = serverError {
        return .signInRequired(
          guest: guest, rejected: rejected, canUseAppleAccount: canUseAppleAccount)
      }
      return .other(serverError.localizedDescription)
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain {
      switch nsError.code {
      case NSFileReadNoPermissionError: return .noPermission
      case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return .notFound
      default: break
      }
    }
    if nsError.domain == NSPOSIXErrorDomain {
      switch nsError.code {
      case Int(EACCES), Int(EPERM): return .noPermission
      case Int(ENOENT): return .notFound
      default: break
      }
    }
    return .other(nsError.localizedDescription)
  }

  private static func message(for error: ArchiveReadError) -> String {
    switch error {
    case .encryptedUnsupported:
      return String(
        localized: "This archive is encrypted. Ocelot cannot open encrypted 7z or RAR archives.")
    case .passwordRequired, .wrongPassword:
      return String(localized: "This archive needs a password.")
    case .truncated:
      return String(localized: "The archive is incomplete or damaged.")
    case .corrupt(let reason):
      return String(localized: "The archive could not be read (\(reason)).")
    case .unsupportedEntry(let what):
      return String(localized: "Unsupported archive content: \(what).")
    case .integrity(let reason):
      return String(localized: "The archive failed verification: \(reason).")
    case .toolFailed(_, let message):
      return message.isEmpty ? String(localized: "The archive could not be read.") : message
    case .timedOut:
      return String(localized: "Reading the archive took too long.")
    }
  }

  /// A server may hold two names that differ only in their Unicode form
  /// (composed and decomposed é): one id, so one row. Local volumes cannot.
  /// The user is told once per folder, as a warning in the window: an
  /// item that is there is not shown.
  private func noteSameLookingNames(_ hidden: Int, in url: URL) {
    guard sameLookingNamesNoted != url else { return }
    sameLookingNamesNoted = url
    let folder = title
    let text =
      hidden == 1
      ? String(
        localized:
          "“\(NameDirection.isolated(folder))” holds one more item whose name looks the same as another’s; one of them is shown."
      )
      : String(
        localized:
          "“\(NameDirection.isolated(folder))” holds \(hidden) more items whose names look the same as others’; one of each is shown."
      )
    window?.post(text, level: .warning)
  }
}
