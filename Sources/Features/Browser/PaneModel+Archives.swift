import Foundation

/// A protected zip asked for its password; `retry` repeats the action that needed it.
struct PasswordPrompt: Identifiable {
  let id = UUID()
  let archive: URL
  /// A password was already given for this archive and did not open the item.
  var wasTried = false
  let retry: () -> Void
}

/// The status bar while items are made local for an action: extracted from
/// an archive or downloaded from a server. Which one is said by the step
/// itself, never guessed from the folder the pane shows.
struct LocalCopyProgress: Equatable {
  enum Activity: Equatable { case extracting, downloading }
  var activity: Activity
  /// 0…1.
  var fraction: Double
}

/// Browsing inside archives: entering, materializing entries into
/// real files for Quick Look / Open / Copy / drag, extracting whole archives.
extension PaneModel {
  var isInsideArchive: Bool { ArchiveURL.isArchiveURL(currentURL) }

  /// What the session remembers: a pane inside an archive restores to the
  /// archive's folder; a pane on a server restores to Home (servers are
  /// reached from the sidebar, and a saved one may be slow to answer at launch).
  var sessionPath: String {
    if listsVirtually { return StandardLocations.home.path }
    return (Self.archiveFolder(of: currentURL) ?? currentURL).path
  }

  var archiveProvider: ArchiveProvider? {
    providers.provider(forScheme: ArchiveURL.scheme) as? ArchiveProvider
  }

  /// The real folder an archive URL lives in (its own folder for the root).
  static func archiveFolder(of url: URL) -> URL? {
    ArchiveURL.location(of: url)?.archiveFile.deletingLastPathComponent()
  }

  // MARK: Materializing

  /// Starts the status bar's "Extracting…" or "Downloading…" and returns the
  /// handler that updates it. Updates hop to the main actor late; one from a
  /// run that already ended carries an old generation and is dropped.
  func beginLocalCopyProgress(_ activity: LocalCopyProgress.Activity)
    -> @Sendable (Int64, Int64) -> Void
  {
    localCopyGeneration &+= 1
    let generation = localCopyGeneration
    localCopyProgress = LocalCopyProgress(activity: activity, fraction: 0)
    return { [weak self] done, total in
      Task { @MainActor [weak self] in
        guard let self, self.localCopyGeneration == generation else { return }
        // An entry whose listed size wrapped (zip without ZIP64) delivers more than listed.
        self.localCopyProgress?.fraction = total > 0 ? min(1, Double(done) / Double(total)) : 0
      }
    }
  }

  func endLocalCopyProgress() {
    localCopyGeneration &+= 1
    localCopyProgress = nil
  }

  /// Real files for `urls`: identity for files on disk, extraction for archive
  /// entries, a download for items on a server. Nil when a password prompt
  /// was shown — `retry` runs the whole action again once the user typed one.
  /// `editing`: the files go to another app that may save them, so a file
  /// from a server comes from `RemoteEdits` and a file from an archive from
  /// `ArchiveEdits`, which keep what is saved.
  func localURLs(for urls: [URL], editing: Bool = false, retry: @escaping () -> Void) async throws
    -> [URL]?
  {
    try await localFiles(for: urls, editing: editing, retry: retry)?.urls
  }

  /// The real files, and what the downloads among them brought down under
  /// new names (`RemoteTransfers.localNames`), for callers that tell the user.
  struct LocalFiles {
    let urls: [URL]
    let renamed: [RenamedItem]
  }

  func localFiles(for urls: [URL], editing: Bool = false, retry: @escaping () -> Void)
    async throws -> LocalFiles?
  {
    let archived = urls.filter { ArchiveURL.isArchiveURL($0) }
    let remote = urls.filter { RemoteURL.isRemote($0) }
    guard !archived.isEmpty || !remote.isEmpty else { return LocalFiles(urls: urls, renamed: []) }
    defer { endLocalCopyProgress() }
    var replacements: [URL: URL] = [:]
    var renamed: [RenamedItem] = []
    if !archived.isEmpty, let provider = archiveProvider {
      let report = beginLocalCopyProgress(.extracting)
      do {
        let before = editing ? try await entries(of: archived, provider: provider) : []
        let extracted = try await provider.materialize(
          archived, progress: report, keptEdits: reportKeptEdits(),
          leftOut: { [weak self] left in
            Task { @MainActor [weak self] in self?.reportLeftOut(left) }
          })
        let handedOut =
          editing
          ? try await editableCopies(
            of: archived, entries: before, extracted: extracted, provider: provider)
          : extracted
        for (url, local) in zip(archived, handedOut) { replacements[url] = local }
      } catch FileSystemError.passwordRequired(let path) {
        askForPassword(of: URL(fileURLWithPath: path), then: retry)
        return nil
      }
    }
    if !remote.isEmpty {
      let report = beginLocalCopyProgress(.downloading)
      for (index, url) in remote.enumerated() {
        report(Int64(index), Int64(remote.count))
        if editing, !url.hasDirectoryPath, let edits = remoteEdits, edits.handles(url) {
          replacements[url] = try await edits.localCopy(of: url)
          continue
        }
        let copy = try await providers.require(url).localCopy(url)
        replacements[url] = copy.url
        renamed += copy.renamed
      }
    }
    return LocalFiles(urls: urls.map { replacements[$0] ?? $0 }, renamed: renamed)
  }

  /// The files another app may save: each archive file's copy that
  /// `ArchiveEdits` watches, in place of the extraction (which Quick Look,
  /// Copy and drag go on using). Folders stay as extracted.
  /// `entries` were listed before the extraction: when the listing says the
  /// same after it, the extracted file is that entry's content.
  private func editableCopies(
    of archived: [URL], entries: [ArchiveEntry?], extracted: [URL], provider: ArchiveProvider
  ) async throws -> [URL] {
    guard let edits = archiveEdits else { return extracted }
    guard try await self.entries(of: archived, provider: provider) == entries else {
      throw ArchiveUpdateError.archiveChangedMeanwhile
    }
    var copies: [URL] = []
    for ((url, entry), local) in zip(zip(archived, entries), extracted) {
      guard let location = ArchiveURL.location(of: url), let entry, !entry.isDirectory else {
        copies.append(local)
        continue
      }
      copies.append(
        try await edits.localCopy(of: entry, in: location.archiveFile, extracted: local))
    }
    return copies
  }

  private func entries(of archived: [URL], provider: ArchiveProvider) async throws
    -> [ArchiveEntry?]
  {
    var entries: [ArchiveEntry?] = []
    for url in archived {
      guard let location = ArchiveURL.location(of: url) else {
        entries.append(nil)
        continue
      }
      let index = try await provider.open(location.archiveFile).index
      entries.append(index.entry(at: location.innerPath))
    }
    return entries
  }

  /// A file opened from an archive and saved by an app is not the archive's
  /// content: a fresh copy was extracted, and the user learns where the
  /// changed one is kept (a temporary folder, emptied after a day).
  private func reportKeptEdits() -> @Sendable ([URL]) -> Void {
    { [weak self] kept in
      Task { @MainActor [weak self] in self?.alertMessage = Self.keptEditsMessage(kept) }
    }
  }

  static func keptEditsMessage(_ kept: [URL]) -> String? {
    guard let first = kept.first else { return nil }
    let folder = commonFolder(of: kept)
    if kept.count == 1 {
      return String(
        localized:
          "“\(NameDirection.isolated(first.lastPathComponent))” was changed after it was opened from the archive, so a fresh copy was extracted. The changed file is kept in \(folder) for a day."
      )
    }
    return String(
      localized:
        "Files were changed after they were opened from the archive (\(kept.count)), so fresh copies were extracted. The changed files are kept in \(folder) for a day."
    )
  }

  /// The deepest folder holding all of `files`.
  private static func commonFolder(of files: [URL]) -> String {
    var common = files.first?.deletingLastPathComponent().pathComponents ?? []
    for file in files.dropFirst() {
      let components = file.deletingLastPathComponent().pathComponents
      let shared = zip(common, components).prefix { mine, theirs in mine == theirs }.count
      common = Array(common.prefix(shared))
    }
    return NSString.path(withComponents: common)
  }

  /// Drag-out: resolves lazily when the drop lands (no prompt possible there,
  /// so a protected entry simply fails the drop).
  nonisolated func localCopyForDrag(_ url: URL) async throws -> URL {
    guard !url.isFileURL else { return url }
    let copy = try await providers.require(url).localCopy(url)
    if !copy.renamed.isEmpty {
      await MainActor.run { self.window?.postRenamedDownloads(copy.renamed) }
    }
    if !copy.leftOut.isEmpty { await MainActor.run { self.reportLeftOut(copy.leftOut) } }
    return copy.url
  }

  /// Asked again after a password: it was wrong, or the data is damaged,
  /// which reads the same once it is decrypted.
  private func askForPassword(of archive: URL, then retry: @escaping () -> Void) {
    let wasTried = archiveProvider?.hasPassword(for: archive) ?? false
    passwordPrompt = PasswordPrompt(archive: archive, wasTried: wasTried, retry: retry)
  }

  func submitPassword(_ password: String, for prompt: PasswordPrompt) {
    archiveProvider?.setPassword(password, for: prompt.archive)
    passwordPrompt = nil
    prompt.retry()
  }

  // MARK: Actions that need real files (Quick Look: PaneModel+QuickLook)

  /// Opens the files among `items` with their default app; archive entries are extracted first.
  func openFiles(_ items: [FileItem]) {
    let files = items.filter { !$0.canEnter }
    guard !files.isEmpty else { return }
    if files.allSatisfy(\.url.isFileURL) {
      for file in files { WorkspaceService.open(file.url) }
      return
    }
    Task {
      await performMutation(title: String(localized: "Open"), changesFiles: false) {
        guard
          let locals = try await self.localURLs(
            for: files.map(\.url), editing: true, retry: { self.openFiles(files) })
        else { return }
        for local in locals { WorkspaceService.open(local) }
      }
    }
  }

  func copySelection() { copy(selectedItems) }

  /// Puts `items` on the clipboard; entries of an archive or a server are
  /// made local first.
  func copy(_ items: [FileItem]) {
    guard !items.isEmpty else { return }
    if items.allSatisfy(\.url.isFileURL) {
      clipboard.copy(items.map(\.url))
      return
    }
    Task {
      await performMutation(title: String(localized: "Copy"), changesFiles: false) {
        guard
          let locals = try await self.localURLs(
            for: items.map(\.url), retry: { self.copy(items) })
        else { return }
        self.clipboard.copy(locals)
      }
    }
  }

  // MARK: Extracting whole archives

  /// "Extract to Here": every selected archive into a folder named after it, next to it.
  func extractSelectionHere() {
    let archives = selectedItems.filter(\.isArchive).map(\.url)
    guard !archives.isEmpty, currentURL.isFileURL else { return }
    extract(archives, into: currentURL)
  }

  /// "Extract All…": the user picks the destination folder.
  func extractSelectionChoosingFolder() {
    let archives = selectedItems.filter(\.isArchive).map(\.url)
    extractChoosingFolder(archives, startingAt: currentURL.isFileURL ? currentURL : nil)
  }

  private func extractChoosingFolder(_ archives: [URL], startingAt start: URL?) {
    guard !archives.isEmpty else { return }
    chooseExtractionFolder(startingAt: start) { self.extract(archives, into: $0) }
  }

  func chooseExtractionFolder(startingAt start: URL?, then extract: @escaping (URL) -> Void) {
    Task {
      guard
        let folder = await PanelService.chooseFolder(
          title: String(localized: "Extract To"),
          prompt: String(localized: "Extract"),
          startingAt: start)
      else { return }
      extract(folder)
    }
  }

  /// No question first, however large: the space check refuses what does
  /// not fit, and an archive that fits is extracted as asked.
  /// `whenMade` is told of each folder made, for a caller that shows it itself.
  func extract(
    _ archives: [URL], into destination: URL,
    whenMade: ((CreatedRecord) async -> Void)? = nil
  ) {
    guard let provider = archiveProvider else { return }
    Task {
      let need =
        (try? await provider.extractionNeed(of: archives.map { ArchiveURL.root(of: $0) }))
        ?? SpaceNeed()
      if let shortfall = await Self.extractionShortfall(
        need, into: destination, space: operations.volumeSpace)
      {
        alertMessage = shortfall.message
        return
      }
      await performMutation(title: String(localized: "Extract")) {
        for archive in archives {
          try await self.extractOne(
            archive, into: destination, provider: provider, whenMade: whenMade)
        }
      }
    }
  }

  /// Extraction writes only to the destination's disk (no staging copy on
  /// the startup disk), so that is the one disk that needs the room.
  private static func extractionShortfall(
    _ need: SpaceNeed, into destination: URL, space: VolumeSpace
  ) async -> SpaceShortfall? {
    await Task.detached(priority: .userInitiated) {
      SpaceCheck.shortfall(of: need, onVolumeOf: destination, space: space)
    }.value
  }

  /// Extraction goes straight into a fresh "<name>" folder, which is one
  /// Undo step once it is complete. A run that fails leaves nothing: the
  /// provider removes what it wrote, and the empty folder is removed too. The
  /// user did not make it and would not know it in the Trash.
  private func extractOne(
    _ archive: URL, into destination: URL, provider: ArchiveProvider,
    whenMade: ((CreatedRecord) async -> Void)?
  ) async throws {
    let local = try providers.require(destination)
    let folder = try await local.createFolder(
      in: destination, name: Self.extractionFolderName(for: archive))
    let report = beginLocalCopyProgress(.extracting)
    defer { endLocalCopyProgress() }
    do {
      reportLeftOut(try await provider.extractAll(archive, into: folder, progress: report))
    } catch {
      let isRemoved = await Task.detached { FileOperations.removeEmptyFolder(folder) }.value
      if !isRemoved { _ = try? await local.trash([folder]) }
      guard case FileSystemError.passwordRequired(let path) = error else { throw error }
      askForPassword(of: URL(fileURLWithPath: path)) { [weak self] in
        self?.extract([archive], into: destination, whenMade: whenMade)
      }
      return
    }
    let created = CreatedRecord.of(folder)
    undo.register(.create(title: String(localized: "Extract"), [created]))
    if let whenMade {
      await whenMade(created)
      return
    }
    if currentURL == destination.standardizedFileURL {
      await reloadAndWait()
      selection = [folder.path]
    }
  }

  /// "report.tar.gz" → "report", "photos.zip" → "photos".
  static func extractionFolderName(for archive: URL) -> String {
    var name = archive.deletingPathExtension().lastPathComponent
    if name.lowercased().hasSuffix(".tar") { name = String(name.dropLast(4)) }
    return name.isEmpty ? archive.lastPathComponent : name
  }
}
