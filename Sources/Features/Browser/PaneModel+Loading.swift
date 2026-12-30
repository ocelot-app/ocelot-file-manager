import Foundation

/// The mutation gate and loading a folder's listing.
extension PaneModel {
  /// Why a folder could not be listed; the pane shows `message` in its place.
  enum LoadError: Equatable {
    /// macOS keeps the folder from Ocelot (its privacy protection).
    case privacyDenied
    /// The permissions of the item or its server's rules; the text says which item.
    case noPermission(String)
    case notFound
    case noProvider(String)
    /// Nothing the user can do here changes it: no Retry.
    case unsupported(String)
    /// A network volume did not answer within NetworkIO's budget.
    case serverNotResponding
    /// A file server listed as a place wants a name and password.
    case signInRequired(guest: NetworkGuestAccess, refused: Int32?, canUseAppleAccount: Bool)
    case other(String)

    var message: String {
      switch self {
      case .privacyDenied: return String(localized: "No permission to access this folder.")
      case .noPermission(let text), .unsupported(let text): return text
      case .notFound: return String(localized: "This folder does not exist.")
      case .noProvider(let scheme):
        return String(localized: "No provider for “\(NameDirection.isolated(scheme))” locations.")
      case .serverNotResponding:
        return String(
          localized:
            "The server isn’t responding. Check the connection, retry, or disconnect the volume.")
      case .signInRequired(let guest, let refused, let canUseAppleAccount):
        return NetworkServerError.signInRequired(
          guest: guest, refused: refused, canUseAppleAccount: canUseAppleAccount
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
  /// `changesFiles` is false for work that quitting cuts short without a
  /// trace (a temporary copy made for Open): Quit asks nothing for it.
  func performMutation(
    title: String, changesFiles: Bool = true, _ body: @escaping () async throws -> Void
  ) async {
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
      if changesFiles {
        try await operations.changingFiles(body)
      } else {
        try await body()
      }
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

    pacer.listingBegan()
    guard let provider = providers.resolve(url) else {
      forgetListing()
      pacer.listingEnded()
      isLoading = false
      loadError = .noProvider(url.scheme ?? "file")
      return Task {}
    }

    if !silent {
      isLoading = true
      loadError = nil
      forgetListingOfAnotherPlace(generation: generation)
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
        if !network { self.watchBeforeListing(url) }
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
      if let self, generation == self.loadGeneration { self.pacer.listingEnded() }
    }
  }

  /// Reading a big archive or a slow disk takes long enough to click a row,
  /// and the rows on screen are still those of the previous place under the
  /// name of the new one. Past the moment a quick listing needs, they go.
  private func forgetListingOfAnotherPlace(generation: Int) {
    staleListingTask?.cancel()
    guard listedURL != currentURL else { return }
    staleListingTask = Task { [weak self] in
      try? await Task.sleep(for: Timing.spinnerDelay)
      guard !Task.isCancelled, let self, generation == self.loadGeneration, self.isLoading else {
        return
      }
      self.forgetListing()
    }
  }

  private func forgetListing() {
    resortGeneration &+= 1  // a re-sort of the old rows must not bring them back
    listedURL = nil
    rawItems = []
    if !showsSearchResults { items = [] }
    directoryWritable = false
    showSpace(FSAccess.DirectoryStats())
  }

  private func showSpace(_ stats: FSAccess.DirectoryStats) {
    isVolumeRoot = stats.isVolumeRoot
    freeSpace = stats.availableCapacity
    totalSpace = stats.totalCapacity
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
    showSpace(stats)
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
    applyListing(listing, sorted: sorted, stats: stats, silent: silent)
    listedURL = url
    relocationStreak = 0
    isLoading = false
    folderSizesListingLoaded(listing)
    if isLive {
      if network {
        startWatching()
      } else if !isWatching(url) {
        startWatching()
      }
    }
    refreshPluginColumns()
  }

  private func listingFailed(_ error: Error, generation: Int) {
    guard generation == loadGeneration else { return }
    clearSlow()
    applyListing([], sorted: [], stats: FSAccess.DirectoryStats(), silent: true)
    showSpace(FSAccess.DirectoryStats())
    listedURL = currentURL
    loadError = classify(error)
    isLoading = false
    if case .notFound = loadError { relocate() }
  }

  private func applyListing(
    _ listing: [FileItem], sorted: [FileItem], stats: FSAccess.DirectoryStats, silent: Bool
  ) {
    resortGeneration &+= 1  // a re-sort started before this load must not overwrite it
    directoryWritable = stats.isWritable
    refreshNetworkConnection()
    rawItems = listing
    attachment?.listingChanged(in: self)
    if showsSearchResults {
      // A silent listing follows a change somebody else made.
      if silent && !listsVirtually { dropVanishedResults() } else { refreshSearchResults() }
      return
    }
    let visible = visibleItems(sorted)
    if visible != items { items = visible }  // .DS_Store churn must not re-render
    keepSelection(within: Set(visible.map(\.id)))
  }

  /// What the list does not show is not selected: the status bar and the
  /// commands count only items the user can see.
  func keepSelection(within shown: Set<FileItem.ID>) {
    let kept = selection.intersection(shown)
    guard kept != selection else { return }
    suppressActivation = true
    selection = kept
    suppressActivation = false
  }

  /// Writable/root/capacity probes, off the main actor; with a timeout on network volumes.
  /// A server answers for itself; inside an archive nothing is writable.
  private nonisolated static func stats(
    for url: URL, network: Bool, provider: any FileSystemProvider
  ) async -> FSAccess.DirectoryStats {
    // A server that lists the folder but does not say what may be done in it
    // refuses the change itself, with its reason: the commands stay on.
    let unanswered = FSAccess.DirectoryStats(isWritable: true)
    if !url.isFileURL {
      return (try? await provider.directoryStats(url))
        ?? (provider.isRemote ? unanswered : FSAccess.DirectoryStats())
    }
    if network {
      return
        (try? await NetworkIO.run(timeout: NetworkIO.statTimeout, path: url.path) {
          FSAccess.directoryStats(url)
        })
        ?? unanswered
    }
    return FSAccess.directoryStats(url)
  }

  /// Whether a slow listing here is a server's doing. An archive takes long
  /// because it is big: there is no server to wait for, nothing to disconnect.
  var waitsForServer: Bool { !isInsideArchive && (isNetworkVolume || isNetworkServerView) }

  /// Flags the pane as waiting on a slow server once a load outlasts `slowThreshold`.
  func startSlowTimer(generation: Int, after delay: Duration = PaneModel.slowThreshold) {
    slowTask?.cancel()
    slowTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self, generation == self.loadGeneration,
        self.waitsForServer
      else { return }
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

  private func classify(_ error: Error) -> LoadError {
    if let fsError = error as? FileSystemError, case .timedOut = fsError {
      return waitsForServer || isRemote
        ? .serverNotResponding : .other(ErrorText.message(for: error))
    }
    if case ArchiveReadError.encryptedUnsupported = error {
      return .unsupported(ErrorText.message(for: error))
    }
    if let archiveError = error as? ArchiveReadError {
      return .other(ErrorText.message(for: archiveError))
    }
    if let serverError = error as? NetworkServerError {
      if case .signInRequired(let guest, let refused, let canUseAppleAccount) = serverError {
        return .signInRequired(
          guest: guest, refused: refused, canUseAppleAccount: canUseAppleAccount)
      }
      return .other(serverError.localizedDescription)
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain {
      switch nsError.code {
      case NSFileReadNoPermissionError: return permissionError(nsError)
      case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return .notFound
      default: break
      }
    }
    if nsError.domain == NSPOSIXErrorDomain {
      switch nsError.code {
      case Int(EACCES), Int(EPERM): return permissionError(nsError)
      case Int(ENOENT): return .notFound
      default: break
      }
    }
    return .other(nsError.localizedDescription)
  }

  /// macOS answers "not permitted" for a folder it protects, and "access
  /// denied" for ordinary permissions. Only the first is changed in System
  /// Settings, and only for a folder of this Mac.
  private func permissionError(_ error: NSError) -> LoadError {
    guard !isInsideArchive else { return .noPermission(error.localizedDescription) }
    guard currentURL.isFileURL, !isNetworkVolume, Self.posixCode(of: error) == EPERM else {
      return .noPermission(String(localized: "No permission to access this folder."))
    }
    return .privacyDenied
  }

  private static func posixCode(of error: NSError) -> Int32? {
    var current: NSError? = error
    while let nsError = current {
      if nsError.domain == NSPOSIXErrorDomain { return Int32(exactly: nsError.code) }
      current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return nil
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
