import Foundation

/// What a command does for a row of the sidebar tree. Kept beside the
/// command, not derived from it: the pane's version reads the pane's
/// selection and folder, and a row is neither.
struct TreeCommand {
  /// Whether the row's menu offers the command at all.
  let applicable: (TreeSubject, PaneModel) -> Bool
  /// Whether the pane that would carry it out is free; false only dims it.
  let enabled: CommandRegistry.PanePredicate
  let execute: (TreeSubject, PaneModel) -> Void
}

extension CommandRegistry {
  /// Offers a registered context-menu command on the tree's rows too; without
  /// `enabled` it waits while the pane changes files or a name is typed.
  func offerInTree(
    _ id: CommandID, applicable: @escaping (TreeSubject, PaneModel) -> Bool = { _, _ in true },
    enabled: PanePredicate? = nil,
    execute: @escaping (TreeSubject, PaneModel) -> Void
  ) {
    setTreeCommand(
      id, TreeCommand(applicable: applicable, enabled: enabled ?? Self.ready, execute: execute))
  }

  func isApplicable(_ id: CommandID, tree subject: TreeSubject, pane: PaneModel) -> Bool {
    guard subject.role.offers(id) else { return false }
    if pluginCommandIDs.contains(id) { return pluginApplies(id, to: subject) }
    return treeCommands[id]?.applicable(subject, pane) ?? false
  }

  func isEnabled(_ id: CommandID, tree subject: TreeSubject, pane: PaneModel) -> Bool {
    guard isApplicable(id, tree: subject, pane: pane) else { return false }
    return treeCommands[id]?.enabled(pane) ?? true
  }

  /// A row is always one item, so a title that counts items has nothing to count.
  func title(for id: CommandID, tree subject: TreeSubject, pane: PaneModel) -> String {
    title(for: id, pane: pane, selection: [subject.item])
  }

  func perform(_ id: CommandID, tree subject: TreeSubject, pane: PaneModel) {
    guard isEnabled(id, tree: subject, pane: pane) else { return }
    if pluginCommandIDs.contains(id) {
      commands[id]?.execute(context(for: subject, pane: pane), pane)
    } else {
      treeCommands[id]?.execute(subject, pane)
    }
  }

  /// What a plugin is told: the row's item, and the folder holding it.
  func context(for subject: TreeSubject, pane: PaneModel) -> CommandContext {
    let path = subject.item.url.path
    return CommandContext(
      selectionPaths: [path],
      directoryPath: subject.holder?.path ?? (path as NSString).deletingLastPathComponent,
      paneID: pane.id.uuidString,
      surface: .selection)
  }

  /// Plugins receive paths; an archive's entries have none on disk, so only
  /// a plugin that names their scheme is offered them.
  private func pluginApplies(_ id: CommandID, to subject: TreeSubject) -> Bool {
    guard let rule = commands[id]?.descriptor.availability else { return false }
    if !subject.isOnDisk, let scheme = subject.item.url.scheme,
      !(rule.schemes?.contains(scheme) ?? false)
    {
      return false
    }
    return rule.allows(selection: [subject.item], directoryWritable: subject.holderTakesItems)
  }

  // MARK: Built-ins

  func registerTreeCommands(windowOpener: WindowOpener) {
    offerInTree(.openInNewTab) { subject, pane in
      pane.window?.newTab(startingAt: subject.entry)
    }
    offerInTree(.open) { subject, pane in pane.navigate(to: subject.entry) }
    offerInTree(.openInNewWindow) { subject, _ in windowOpener.open(subject.entry) }
    let noNameTyped: PanePredicate = { !$0.isEditingField }
    offerInTree(.quickLook, enabled: noNameTyped) { subject, pane in
      pane.showQuickLook(of: subject.item)
    }
    offerInTree(.addToFavorites) { subject, pane in
      subject.isOnDisk && subject.item.isNavigable && !pane.isFavorite(subject.item.url)
    } execute: { subject, pane in
      pane.window?.sidebar?.addFavorite(subject.item.url, reportingTo: pane)
    }
    let always: PanePredicate = { _ in true }
    offerInTree(.getInfo, enabled: always) { subject, pane in
      pane.window?.showProperties(of: subject)
    }
    registerTreeCreation()
    registerTreeClipboard()
    registerTreeRemoval()
  }

  private func registerTreeCreation() {
    let besideIt: (TreeSubject, PaneModel) -> Bool = { subject, _ in
      subject.isOnDisk && subject.holderTakesItems
    }
    offerInTree(.compress, applicable: besideIt) { subject, pane in
      pane.compressTreeItem(subject)
    }
    offerInTree(.makeAlias, applicable: besideIt) { subject, pane in
      pane.makeAliasOfTreeItem(subject)
    }
    offerInTree(.extractHere) { subject, _ in
      subject.isOnDisk && subject.item.isArchive && subject.holderTakesItems
    } execute: { subject, pane in
      if let folder = subject.holder { pane.extractTreeItem(subject, into: folder) }
    }
    offerInTree(.extractTo) { subject, _ in
      subject.isOnDisk && subject.item.isArchive
    } execute: { subject, pane in
      pane.chooseExtractionFolder(startingAt: subject.holder) { folder in
        pane.extractTreeItem(subject, into: folder)
      }
    }
  }

  private func registerTreeClipboard() {
    let mayGo: (TreeSubject, PaneModel) -> Bool = { subject, _ in subject.mayGo }
    offerInTree(.cut, applicable: mayGo) { subject, pane in
      pane.cutTreeItem(subject)
    }
    offerInTree(.copy) { subject, pane in pane.copy([subject.item]) }
    let takesFiles: (TreeSubject, PaneModel) -> Bool = { subject, pane in
      subject.entryTakesItems && pane.clipboard.hasFileURLs
    }
    offerInTree(.paste, applicable: takesFiles) { subject, pane in
      pane.paste(intoTreeItem: subject)
    }
    offerInTree(.pasteAlias, applicable: takesFiles) { subject, pane in
      pane.createAliases(
        to: pane.clipboard.readFileURLs(), in: subject.entry, title: "Paste Alias")
    }
    offerInTree(.pasteSymbolicLink, applicable: takesFiles) { subject, pane in
      pane.createSymbolicLinks(to: pane.clipboard.readFileURLs(), in: subject.entry)
    }
  }

  private func registerTreeRemoval() {
    let mayGo: (TreeSubject, PaneModel) -> Bool = { subject, _ in subject.mayGo }
    offerInTree(.rename, applicable: mayGo) { subject, pane in
      pane.window?.sidebar?.beginRename(subject, pane: pane)
    }
    offerInTree(.moveToTrash, applicable: mayGo) { subject, pane in
      pane.requestTrash(of: subject)
    }
    offerInTree(.deletePermanently, applicable: mayGo) { subject, pane in
      pane.requestPermanentDelete(of: subject)
    }
  }
}
