import Foundation

/// Keeping the listing fresh: a kqueue watcher chain on local volumes; on
/// network volumes and servers the shared NetworkRefresher (SMB
/// notifications plus a safety check, cheap checks elsewhere); and following
/// the folder by inode when it or an ancestor is renamed or removed.
extension PaneModel {
  /// Background tabs drop their watchers (fd budget) and reload on activation.
  func setLive(_ live: Bool) {
    guard live != isLive else { return }
    isLive = live
    if live {
      if needsReload {
        needsReload = false
        load()  // notFound → relocate() heals a vanished folder
      } else {
        startWatching()
      }
    } else {
      watcher?.cancel()
      watcher = nil
      networkRefresher.unsubscribe(self)
      pacer.forgetChanges()
      needsReload = true
    }
  }

  // MARK: Watcher chain

  /// (Re)creates the watcher chain and inode references for the current folder.
  /// Called after every successful load whose folder differs from the watched one,
  /// and unconditionally after any location event (a recreated folder with the
  /// same name has a new inode — the old descriptor would stay silent forever).
  func startWatching() {
    watcher?.cancel()
    watcher = nil
    guard isLive else {
      networkRefresher.unsubscribe(self)
      return
    }
    guard currentURL.isFileURL else {
      references?.cancel()
      references = nil
      // A server is checked through its provider's stamp; archive contents never change under us (⌘R re-reads).
      if isNetworkVolume {
        let providers = self.providers
        networkRefresher.subscribe(self, to: currentURL) { url in
          await providers.resolve(url)?.folderStamp(url)
        }
      } else {
        networkRefresher.unsubscribe(self)
      }
      return
    }
    if isNetworkVolume {
      // No ancestor chain and no bookmarks: each open(2) on a share is a
      // request that blocks with a dead server, and on SMB each watch takes
      // a notification slot. A renamed ancestor shows up as a failed listing.
      references?.cancel()
      references = nil
      networkRefresher.subscribe(self, to: currentURL)
      return
    }
    networkRefresher.unsubscribe(self)
    let watched = currentURL
    watcher = makeWatcher(for: watched)
    references?.cancel()
    references = Task.detached(priority: .utility) { Self.ancestorReferences(of: watched) }
  }

  private func makeWatcher(for watched: URL) -> DirectoryPathWatcher? {
    DirectoryPathWatcher(url: watched) { [weak self] change in
      Task { @MainActor [weak self] in self?.handleWatchChange(change, for: watched) }
    }
  }

  /// The watcher reports by path: one spelling of a folder may end in "/".
  func isWatching(_ url: URL) -> Bool {
    watcher?.url.path == url.standardizedFileURL.path
  }

  /// Watches a local folder before it is listed: a change made between the
  /// listing and the start of the watch would go unseen. A folder that cannot
  /// be watched is most likely gone; the references that lead to where it
  /// moved are then left alone.
  func watchBeforeListing(_ url: URL) {
    guard isLive, url.isFileURL, !isWatching(url), let early = makeWatcher(for: url) else {
      return
    }
    networkRefresher.unsubscribe(self)
    watcher?.cancel()
    watcher = early
    references?.cancel()
    references = Task.detached(priority: .utility) { Self.ancestorReferences(of: url) }
  }

  private nonisolated static func ancestorReferences(of url: URL) -> [FileReference] {
    var refs: [FileReference] = []
    var cursor: URL? = url
    while let current = cursor, current.path != "/", !Task.isCancelled {
      if let ref = FileReference(url: current) { refs.append(ref) }
      cursor = StandardLocations.parent(of: current)
    }
    return refs
  }

  private func handleWatchChange(_ change: DirectoryPathWatcher.Change, for watched: URL) {
    guard watched == currentURL, isLive else { return }  // stale watcher after navigation
    switch change {
    case .location:
      pacer.forgetChanges()
      relocate()
    case .contents:
      scheduleContentsReload()
    }
  }

  /// FSEvents saw a change in this folder that the kqueue watcher may have
  /// missed (PaneRegistry.fileSystemChanged): re-list like a watcher event.
  func folderChangedElsewhere() {
    guard isLive, currentURL.isFileURL, !isNetworkVolume else { return }
    scheduleContentsReload()
  }

  private func scheduleContentsReload() {
    pacer.changed { [weak self] in self?.reloadFromWatcher() }
  }

  /// Silent: the list on screen stays usable, and a change somebody else made
  /// needs no spinner.
  private func reloadFromWatcher() {
    // Something inside changed: the sizes of this folder and above it are stale.
    folderSizes?.invalidate([currentURL])
    if renamingID != nil {
      reloadDeferredByRename = true  // don't yank the rename field away
      return
    }
    guard let plugins else {
      load(silent: true)  // selection survives by path
      return
    }
    let directory = currentURL.path
    Task { [weak self] in
      await plugins.invalidateColumns(directory: directory)  // one event drops exactly this folder
      self?.load(silent: true)
    }
  }

  /// The rename ended with the listing as it was: what waited for it happens now.
  func applyDeferredReloadIfNeeded() {
    applyDeferredResortIfNeeded()
    guard reloadDeferredByRename else { return }
    reloadDeferredByRename = false
    load()
  }

  // MARK: Relocation

  /// The folder or an ancestor moved/vanished. Follow it by inode when it still
  /// exists outside the Trash; otherwise fall back to the nearest surviving
  /// ancestor (also by inode, so a renamed grandparent is found under its new
  /// name). The probes stat the disk, so they run off the main actor.
  func relocate() {
    let lost = currentURL
    watcher?.cancel()
    watcher = nil
    if leaveVanishedRemoteOrArchive(lost) { return }
    relocationStreak += 1
    guard relocationStreak <= Self.maxRelocationStreak else {
      relocationStreak = 0
      navigate(to: StandardLocations.home)
      showNotice(
        String(
          localized:
            "“\(NameDirection.isolated(lost.lastPathComponent))” keeps disappearing. Showing Home instead."
        ))
      return
    }
    let pendingReferences = self.references
    let generation = loadGeneration
    Task { [weak self] in
      let references = await pendingReferences?.value ?? []
      let found = await Task.detached(priority: .userInitiated) {
        Self.survivingLocation(lost: lost, references: references)
      }.value
      guard let self, generation == self.loadGeneration else { return }
      self.follow(found, lost: lost)
    }
  }

  /// A folder gone on a server goes up (or Home), a vanished archive goes
  /// back to its folder: neither has an inode to follow. False for local folders.
  private func leaveVanishedRemoteOrArchive(_ lost: URL) -> Bool {
    if RemoteURL.isRemote(lost) {
      navigate(to: RemoteURL.parent(of: lost) ?? StandardLocations.home)
      showNotice(
        String(
          localized: "“\(NameDirection.isolated(lost.lastPathComponent))” is not on the server."))
      return true
    }
    guard let location = ArchiveURL.location(of: lost) else { return false }
    // A folder gone from inside an archive leaves the archive open: its top
    // folder is listed, and only if that fails too is the archive itself gone.
    let missing = location.isRoot ? location.archiveFile : lost
    navigate(
      to: location.isRoot
        ? location.archiveFile.deletingLastPathComponent()
        : ArchiveURL.root(of: location.archiveFile))
    showNotice(
      String(
        localized: "“\(NameDirection.isolated(missing.lastPathComponent))” is no longer available."
      ))
    return true
  }

  private func follow(_ found: SurvivingLocation, lost: URL) {
    switch found {
    case .sameFolder(let resolved):
      if resolved != currentURL {
        currentURL = resolved
        history.replaceCurrent(with: resolved)
      }
      load()  // restarts the watcher chain
    case .ancestor(let resolved):
      navigate(to: resolved)
      guard !undo.wasRemovedHere(lost) else { return }
      showNotice(
        String(
          localized:
            "“\(NameDirection.isolated(lost.lastPathComponent))” is no longer available. Showing “\(NameDirection.isolated(resolved.lastPathComponent))” instead."
        ))
    }
  }

  /// Two relocations in a row without a successful listing means the folder is
  /// not coming back; the third goes Home.
  private static let maxRelocationStreak = 2

  private enum SurvivingLocation {
    case sameFolder(URL)
    case ancestor(URL)
  }

  /// A reference is the folder itself only by its original path: the handles
  /// are built in the background, and one for a folder that vanished first is
  /// simply missing — the next one is then an ancestor, not the folder.
  private nonisolated static func survivingLocation(lost: URL, references: [FileReference])
    -> SurvivingLocation
  {
    let lostPath = lost.standardizedFileURL.path
    for ref in references {
      guard let resolved = ref.resolve(), FSAccess.isReadableDirectory(resolved),
        !FileReference.isInTrash(resolved)
      else { continue }
      return ref.originalURL.path == lostPath ? .sameFolder(resolved) : .ancestor(resolved)
    }
    return .ancestor(
      StandardLocations.nearestExistingAncestor(of: lost) { FSAccess.isReadableDirectory($0) })
  }

  // MARK: Network volumes (NetworkRefresher)

  /// On screen = the window is not hidden, minimized or covered.
  var isOnScreen: Bool { !(window?.isOccluded ?? false) }

  /// A listing a check asked for: silent, never on top of another load or
  /// while the user is in the middle of something.
  private var canRefreshQuietly: Bool {
    isLive && isNetworkVolume && !isMutating && !isLoading && !pollInFlight && renamingID == nil
      && !operations.isRunning
  }

  /// Name of the network mount holding the current folder, for the waiting banner.
  var networkVolumeName: String? {
    if RemoteURL.isRemote(currentURL) { return RemoteURL.host(of: currentURL) }
    return MountTable.shared.networkMountPoint(for: currentURL).map {
      URL(fileURLWithPath: $0).lastPathComponent
    }
  }

  /// The mounted share "Disconnect" ejects, or nil where there is none: an
  /// archive, a local folder, a server listed without a mount. The button is
  /// shown only with it, or a click would do nothing.
  var volumeToDisconnect: URL? {
    guard currentURL.isFileURL,
      let mount = MountTable.shared.networkMountPoint(for: currentURL)
    else { return nil }
    return URL(fileURLWithPath: mount, isDirectory: true)
  }

  /// "Disconnect" on a dead share: unmount off the main actor (it may wait for
  /// the server too) and go Home meanwhile.
  func disconnectCurrentVolume() {
    guard let volume = volumeToDisconnect else { return }
    navigate(to: StandardLocations.home)
    Task.detached(priority: .userInitiated) {
      do { try await WorkspaceService.eject(volume) } catch {
        let text = (error as NSError).localizedDescription
        await MainActor.run { [weak self] in
          self?.alertMessage = String(
            localized:
              "Couldn’t disconnect “\(NameDirection.isolated(volume.lastPathComponent))”: \(text)")
        }
      }
      MountTable.shared.refresh()
    }
  }
}

extension PaneModel: NetworkRefreshSubscriber {
  var wantsNetworkChecks: Bool { isLive && isOnScreen }

  /// The active pane of the key window: the folder the user is looking at.
  var isNetworkFocused: Bool {
    guard wantsNetworkChecks, let window, window.isKey else { return false }
    return window.activePane === self
  }

  func networkFolderChanged() {
    guard isLive, isNetworkVolume, currentURL.isFileURL else { return }
    scheduleContentsReload()
  }

  /// The listing tells what happened: gone → relocate, unreachable → "server not responding".
  func networkFolderLost() {
    guard isLive, isNetworkVolume else { return }
    load(silent: true)
  }

  func refreshFromNetworkCheck() async -> Bool {
    guard canRefreshQuietly else { return false }
    pollInFlight = true
    await load(silent: true).value
    pollInFlight = false
    return true
  }
}
