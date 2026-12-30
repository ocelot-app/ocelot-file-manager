import Foundation

/// Everything that changes files: rename, new folder, clipboard, tags,
/// duplicate, compress, drag-and-drop (trash and deletion: PaneModel+Trash). Each goes through `perform` (one
/// at a time, errors to the alert) or the OperationCenter (progress + undo).
extension PaneModel {
  // MARK: Rename

  func beginRename() {
    guard !isMutating, renamesAndDeletesItems, hasInlineRenameField, selectedItems.count == 1,
      let item = selectedItems.first, !refusesEssential([item])
    else { return }
    becomeActive()
    window?.sidebar?.endRename()  // one name is edited at a time
    renamingID = item.id
  }

  func cancelRename() {
    renamingID = nil
    applyDeferredReloadIfNeeded()
  }

  /// The name field is about to vanish (navigation, view switch): drop the
  /// rename and any armed slow click without touching the file.
  func abandonRename() {
    slowClickRenameTask?.cancel()
    guard renamingID != nil else { return }
    renamingID = nil
    reloadDeferredByRename = false  // the caller loads or redraws anyway
    applyDeferredResortIfNeeded()
  }

  /// The field came back as it was opened: a confirmed name the user did not
  /// edit renames nothing, even when trimming would change it (" a.txt") or
  /// the field dropped a control character it cannot show ("Icon" + CR).
  static func isUntouched(_ edited: String, name: String) -> Bool {
    let shownCharacters = name.unicodeScalars.filter { !NameDirection.isControl($0) }
    return edited == name || edited == String(String.UnicodeScalarView(shownCharacters))
  }

  func commitRename(_ newName: String) {
    guard let id = renamingID, let item = item(withID: id) else {
      renamingID = nil
      return
    }
    renamingID = nil
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != item.name, !Self.isUntouched(newName, name: item.name)
    else {
      applyDeferredReloadIfNeeded()
      return
    }
    let title = String(localized: "Rename")
    Task {
      defer { applyDeferredResortIfNeeded() }  // also after a rename that failed
      guard let (_, unlock) = await unlockingIfNeeded([item.url], title: title) else { return }
      var unlockRegistered = false
      defer { if !unlockRegistered, let unlock { self.undo.register(unlock) } }
      await performMutation(title: title) {
        let provider = try self.providers.require(item.url)
        let renamed = try await provider.rename(item.url, to: trimmed)
        let op = await Task.detached { FileOp.renamed(from: item.url, to: renamed) }.value
        self.undo.register(Self.compose(unlock, op, title: title))
        unlockRegistered = true
        if item.isNavigable, item.url.isFileURL {
          self.folderSizes?.folderMoved(from: item.url, to: renamed)
        }
        await self.reloadAndWait()
        self.selection = [renamed.path]
      }
    }
  }

  // MARK: New folder

  func createNewFolder() {
    Task {
      await performMutation(title: String(localized: "New Folder")) {
        let provider = try self.providers.require(self.currentURL)
        let created = try await provider.createFolder(
          in: self.currentURL,
          name: String(localized: "untitled folder"))
        // a server has no Trash to undo into
        if created.isFileURL {
          self.undo.register(
            .create(title: String(localized: "New Folder"), [.disposable(created)]))
        }
        await self.reloadAndWait()
        self.selectNewItem(created.path)
      }
    }
  }

  /// A just-made item is selected and, where the view has a name field for it
  /// (list, icons, the gallery's strip; not grouped results, and not while a
  /// search keeps the listing), its rename begins. `renamingID` with no field to end
  /// it would keep `isEditingText` on and the pane's commands off.
  func selectNewItem(_ id: FileItem.ID) {
    selection = [id]
    if hasInlineRenameField, item(withID: id) != nil { renamingID = id }
  }

  // MARK: Clipboard

  /// Whether a command may put new items "here". Search results lie in many
  /// folders: an item made in the searched one would show in no row.
  var takesNewItems: Bool { directoryWritable && !showsSearchResults }

  /// While a copy runs, Paste stays on: the paste waits its turn.
  var canPaste: Bool {
    clipboard.hasFileURLs && takesNewItems && !isMutating
      && operations.acceptsTransfer(into: currentURL)
  }

  func cutSelection() {
    guard !selection.isEmpty, !refusesEssential(selectedItems) else { return }
    clipboard.cut(selectedURLs)
  }

  /// Paste into the current folder: a cut pasteboard moves, anything else copies.
  /// Goes through the OperationCenter: pre-scan → conflict sheet → progress → undo.
  func paste() {
    let pasteboard = clipboard
    let sources = pasteboard.readFileURLs()
    guard !sources.isEmpty, operations.acceptsTransfer(into: currentURL) else { return }
    let kind: OperationKind = pasteboard.isCutActive ? .move : .copy
    Task { await transfer(sources, kind: kind, into: currentURL) }
  }

  func duplicateSelection() {
    let sources = selectedURLs
    guard !sources.isEmpty, operations.acceptsTransfer(into: currentURL) else { return }
    Task { await transfer(sources, kind: .copy, into: currentURL) }
  }

  /// Runs a copy/move through the OperationCenter; afterwards the pane showing
  /// the destination reloads and selects what landed, and a satisfied cut is
  /// cleared. It may wait in line first. Nil when nothing ran (cancelled
  /// sheet, refused, taken out of line by Cancel All).
  @discardableResult
  func transfer(_ sources: [URL], kind: OperationKind, into destination: URL) async
    -> CompletedRecord?
  {
    if RemoteURL.isRemote(destination) || sources.contains(where: RemoteURL.isRemote) {
      return await transferWithServer(sources, kind: kind, into: destination)
    }
    var sources = sources
    var unlock: FileOp?
    if kind == .move {  // a copy of a locked item is fine; a move trips on it
      guard let checked = await unlockingIfNeeded(sources, title: kind.title), !checked.urls.isEmpty
      else { return nil }
      (sources, unlock) = checked
    }
    guard
      let record = await operations.run(
        kind: kind, sources: sources, destination: destination, undoPrelude: unlock)
    else {
      // the unlocking happened even though the move did not
      if let unlock { undo.register(unlock) }
      return nil
    }
    clipboard.didMove(record.moved.map(\.from))
    for move in record.moved { folderSizes?.folderMoved(from: move.from, to: move.to) }
    if currentURL == destination {
      await reloadAndWait()
      let landed = record.created.map(\.url) + record.moved.map(\.to)
      if !landed.isEmpty { selection = Set(landed.map(\.path)) }
    }
    return record
  }

  // MARK: Tags, compress

  func allSelected(_ items: [FileItem], haveTag tag: String) -> Bool {
    !items.isEmpty && items.allSatisfy { $0.tagNames.contains(tag) }
  }

  /// Adds the tag when not all items have it, otherwise removes it from all.
  /// xattr reads and writes wait for the volume, so they run off the main actor.
  func toggleTag(_ tag: String, on items: [FileItem]) {
    let adding = !allSelected(items, haveTag: tag)
    let urls = items.map(\.url)
    Task {
      await performMutation(title: String(localized: "Tags")) {
        try await Task.detached(priority: .userInitiated) {
          var failed: [String] = []
          for url in urls {
            do {
              var tags = try TagService.read(url)
              if adding {
                if !tags.contains(tag) { tags.append(tag) }
              } else {
                tags.removeAll { $0 == tag }
              }
              try TagService.write(url, tags: tags)
            } catch {
              failed.append(url.lastPathComponent)  // the others still get their tag
            }
          }
          guard failed.isEmpty else {
            throw FileSystemError.unsupported(
              String(
                localized:
                  "The tags of \(failed.joined(separator: ", ")) could not be changed."))
          }
        }.value
        self.load()  // the watcher would do it too; this makes the dots update instantly
        await self.window?.sidebar?.refreshFacts(at: urls)
      }
    }
  }

  func compressSelection() {
    let sources = selectedURLs
    guard !sources.isEmpty else { return }
    let destination = currentURL
    Task {
      await performMutation(title: String(localized: "Compress")) {
        let archive = try await ArchiveService().zip(sources, into: destination)
        self.undo.register(.create(title: String(localized: "Compress"), [.of(archive)]))
        await self.reloadAndWait()
        self.selection = [archive.path]
      }
    }
  }

  // MARK: Drag & drop

  /// Items a drag starting on `item` carries: the whole selection when the item is selected.
  func dragURLs(startingAt item: FileItem) -> [URL] {
    selection.contains(item.id) ? selectedURLs : [item.url]
  }

  /// Drop into `destination`. Internal + same volume → MOVE, otherwise COPY
  /// (the system's convention: a drag within one volume rearranges, anything
  /// else duplicates). ⌥ held at the drop copies, ⌘⌥ creates aliases; `keys`
  /// are those of the drop, for a caller that reads its items after it.
  /// The pre-flight stats the disk, so it runs off the main actor; a drop that
  /// turns out to have nothing to transfer beeps. Returns false only when the
  /// drop cannot be accepted at all (what `DragDrop.Effect.refused` shows).
  @discardableResult
  func handleDrop(
    _ dropped: DroppedItems, into destination: URL, asAliases: Bool? = nil,
    keys: InputSnapshot? = nil
  ) -> Bool {
    let isDownload = dropped.urls.contains(where: RemoteURL.isRemote)
    let isUpload = RemoteURL.isRemote(destination)
    guard dropped.tabID == nil, takesDrop(into: destination, fromServer: isDownload),
      destination.isFileURL || (isUpload && !isDownload)
    else {
      return false  // archives are read-only
    }
    let keys = keys ?? input()
    let wantsAliases = asAliases ?? (keys.isCommandDown && keys.isOptionDown)
    if wantsAliases, !isUpload, !dropped.urls.allSatisfy(\.isFileURL) {
      return false  // an alias needs an original on a disk
    }
    if isUpload || isDownload {  // the pre-flight below stats the disk
      let folder = isUpload ? destination : destination.standardizedFileURL
      Task { await transfer(dropped.urls, kind: .copy, into: folder) }
      return true
    }
    if wantsAliases {
      createAliases(to: dropped.urls, in: destination)
      return true
    }
    // An archive keeps its entries: what is dropped is their extraction in
    // the temporary folder, and Undo of a move would put the user's file there.
    let isFromArchive = dropped.urls.contains(where: ArchiveURL.isArchiveURL)
    let mayMove = dropped.isInternal && !keys.isOptionDown && !isFromArchive
    Task { [weak self] in
      guard let self else { return }
      // Entries dragged out of an archive are extracted first, then copied like files.
      let urls: [URL]?
      do {
        urls = try await localURLs(
          for: dropped.urls,
          retry: { [weak self] in self?.handleDrop(dropped, into: destination, keys: keys) })
      } catch {
        alertMessage = String(localized: "Drop failed: \(ErrorText.message(for: error))")
        return
      }
      guard let urls else { return }  // a password prompt took over; it retries the drop
      let outcome = await Task.detached(priority: .userInitiated) {
        DropPreflight.plan(urls, into: destination, duplicating: keys.isOptionDown)
      }.value
      switch outcome {
      case .rejected:
        FeedbackService.beep()
      case .alreadyThere:
        break
      case .transfer(let sources, let sameVolume):
        let kind: OperationKind = (mayMove && sameVolume) ? .move : .copy
        await transfer(sources, kind: kind, into: destination.standardizedFileURL)
      }
    }
    return true
  }
}
