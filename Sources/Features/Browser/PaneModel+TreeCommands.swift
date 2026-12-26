import Foundation

/// Commands from a sidebar row's menu. The pane lends its undo stack, its
/// questions and its alerts; what is changed is the row's item, and the
/// pane's folder, selection and search stay as the user left them.
/// (Move to Trash and Delete Permanently: PaneModel+Trash.)
extension PaneModel {
  /// The entries of `folders` changed. Panes and trees showing one list it
  /// again: a folder on a network volume reports no change by itself.
  func didChangeFromTree(in folders: Set<URL>) async {
    let changed = Set(folders.map(\.standardizedFileURL))
    operations.onDidChange?(changed)
    window?.sidebar?.relist(changed)
    if let row = window?.inspectedRow, undo.wasRemovedHere(row.item.url) {
      window?.inspectedRow = nil
    }
    let showsChange =
      changed.contains(currentURL.standardizedFileURL) || undo.wasRemovedHere(currentURL)
    if showsChange { await reloadAndWait() }
  }

  // MARK: Clipboard

  func cutTreeItem(_ subject: TreeSubject) {
    guard !refusesEssential([subject.item]), subject.mayGo else { return }
    clipboard.cut([subject.item.url])
  }

  /// Paste into the row's own folder (an alias → its original).
  func paste(intoTreeItem subject: TreeSubject) {
    let sources = clipboard.readFileURLs()
    let folder = subject.entry.standardizedFileURL
    guard !sources.isEmpty, folder.isFileURL, operations.acceptsTransfer(into: folder) else {
      return
    }
    let kind: OperationKind = clipboard.isCutActive ? .move : .copy
    Task {
      guard let record = await transfer(sources, kind: kind, into: folder) else { return }
      let left = record.moved.map { $0.from.deletingLastPathComponent() }
      await didChangeFromTree(in: Set(left + [folder]))
    }
  }

  // MARK: Rename

  /// Gives the row's item the name typed in its row.
  func renameTreeItem(_ subject: TreeSubject, to typed: String) {
    let item = subject.item
    let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !refusesEssential([item]), subject.mayGo, !name.isEmpty, name != item.name,
      !Self.isUntouched(typed, name: item.name)
    else { return }
    let title = String(localized: "Rename")
    Task {
      guard let (_, unlock) = await unlockingIfNeeded([item.url], title: title) else { return }
      // A refusal or a failure leaves the item unlocked: Undo re-locks it.
      var unlockRegistered = false
      defer { if !unlockRegistered, let unlock { self.undo.register(unlock) } }
      await performMutation(title: title) {
        let provider = try self.providers.require(item.url)
        let renamed = try await provider.rename(item.url, to: name)
        let op = await Task.detached { FileOp.renamed(from: item.url, to: renamed) }.value
        self.undo.register(Self.compose(unlock, op, title: title))
        unlockRegistered = true
        if item.isNavigable { self.folderSizes?.folderMoved(from: item.url, to: renamed) }
        await self.didChangeFromTree(in: [item.url.deletingLastPathComponent()])
      }
    }
  }

  // MARK: Tags

  /// Sets the tag, or clears it when the item has it. What the item has is
  /// read now: the menu may have opened before its tags were known, and "not
  /// read" is not "none".
  func toggleTag(_ tag: String, onTreeItem subject: TreeSubject) {
    let url = subject.item.url
    guard subject.takesTags else { return }
    Task {
      await performMutation(title: String(localized: "Tags")) {
        try await Task.detached(priority: .userInitiated) {
          var fresh = url
          fresh.removeAllCachedResourceValues()
          var tags = try TagService.read(fresh)
          if tags.contains(tag) { tags.removeAll { $0 == tag } } else { tags.append(tag) }
          try TagService.write(url, tags: tags)
        }.value
      }
      await window?.sidebar?.readFacts(of: subject).value
      if let holder = subject.holder { await didChangeFromTree(in: [holder]) }
    }
  }

  // MARK: New items beside the row's item

  func compressTreeItem(_ subject: TreeSubject) {
    let source = subject.item.url
    makeBesideTreeItem(subject, title: String(localized: "Compress")) { folder in
      CreatedRecord.of(try await ArchiveService().zip([source], into: folder))
    }
  }

  func makeAliasOfTreeItem(_ subject: TreeSubject) {
    let source = subject.item.url
    makeBesideTreeItem(subject, title: String(localized: "Make Alias")) { folder in
      try await Task.detached(priority: .userInitiated) {
        CreatedRecord.disposable(try FileOperations().createAlias(to: source, in: folder))
      }.value
    }
  }

  /// Extract to Here and Extract All… for an archive's row.
  func extractTreeItem(_ subject: TreeSubject, into folder: URL) {
    extract([subject.item.url], into: folder) { [weak self] created in
      guard let self else { return }
      await self.didChangeFromTree(in: [folder])
      self.showMadeFromTree(created)
    }
  }

  /// What a command on a row made: selected where the pane lists it, else a
  /// notice says where it is.
  private func showMadeFromTree(_ record: CreatedRecord) {
    if item(withID: record.url.path) != nil {
      selection = [record.url.path]
    } else {
      window?.post(made: record)
    }
  }

  /// One undoable step that puts a new item into the folder holding the
  /// row's. The pane selects it only when it shows that folder.
  private func makeBesideTreeItem(
    _ subject: TreeSubject, title: String,
    make: @escaping (_ folder: URL) async throws -> CreatedRecord
  ) {
    guard let folder = subject.holder else { return }
    Task {
      await performMutation(title: title) {
        let created = try await make(folder)
        self.undo.register(.create(title: title, [created]))
        await self.didChangeFromTree(in: [folder])
        self.showMadeFromTree(created)
      }
    }
  }
}
