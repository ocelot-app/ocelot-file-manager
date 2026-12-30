import Foundation

/// A link that leads nowhere: the user decides what to do with it.
struct BrokenLinkPrompt: Identifiable {
  enum Problem: Equatable {
    case originalGone(String)
    /// The original comes back with its disk: nothing to repair or throw away.
    case diskAway(String)
    case cycle(String)
    /// An alias the system cannot follow, without a word where it led.
    case unknown
  }

  let id = UUID()
  let item: FileItem
  let problem: Problem

  /// `link` as the disk has it now; the listing's may be older.
  init(item: FileItem, link: LinkInfo?) {
    self.item = item
    let target = link?.targetURL?.path ?? link?.rawTarget ?? ""
    switch link?.target {
    case .notConnected?: problem = .diskAway(target)
    case .cycle?: problem = .cycle(target)
    case .missing? where !target.isEmpty: problem = .originalGone(target)
    default: problem = .unknown
    }
  }

  var message: String {
    switch problem {
    case .originalGone(let target):
      return String(
        localized: "The original “\(NameDirection.isolated(target))” no longer exists.")
    case .diskAway(let target):
      return String(
        localized:
          "The original “\(NameDirection.isolated(target))” is on a disk that is not connected.")
    case .cycle(let target):
      return String(
        localized:
          "The link points to itself through a chain of links (“\(NameDirection.isolated(target))”)."
      )
    case .unknown: return String(localized: "The original of this link cannot be found.")
    }
  }

  var offersRepair: Bool {
    if case .diskAway = problem { return false }
    return true
  }
}

/// "Edit Link Target…": the symlink being re-pointed and the text being edited.
struct LinkTargetEdit: Identifiable {
  let id = UUID()
  let item: FileItem
  var text: String
}

/// Symbolic links and Finder aliases: a link to a
/// folder is entered at the LINK's path, a link to a file opens the target,
/// broken links ask, aliases and links into network volumes are resolved
/// off the main actor with a timeout before anything happens.
extension PaneModel {
  /// Where a link's target really is, found off the main actor.
  struct ResolvedTarget: Sendable {
    let url: URL
    let isFolder: Bool
    let isPackage: Bool
    let contentType: String?
  }

  // MARK: Opening

  /// Links that need more than a plain navigate. Returns true when handled here.
  func openLink(_ item: FileItem) -> Bool {
    guard let link = item.link else { return false }
    switch (link.kind, link.target) {
    case (.alias, _), (_, .remote):
      resolveThenOpen(item)
    case (_, .missing), (_, .cycle), (_, .notConnected):
      brokenLink = BrokenLinkPrompt(item: item, link: link)
    case (_, .unreachable):
      alertMessage = String(
        localized:
          "Ocelot can’t reach the original of “\(NameDirection.isolated(item.name))”: a folder on the way is not accessible."
      )
    default:
      return false
    }
    return true
  }

  /// Aliases are resolved fully (they follow moved originals); links into a
  /// network volume are probed under NetworkIO's timeout, never on the main actor.
  private func resolveThenOpen(_ item: FileItem) {
    Task {
      await performMutation(title: String(localized: "Open"), changesFiles: false) {
        guard let resolved = try await Self.resolveTarget(of: item) else {
          self.brokenLink = BrokenLinkPrompt(item: item, link: await Self.currentLink(of: item))
          return
        }
        self.open(resolved, through: item)
      }
    }
  }

  private func open(_ resolved: ResolvedTarget, through item: FileItem) {
    if resolved.isFolder && !resolved.isPackage {
      // A symlink keeps its own path; an alias leads to the original.
      navigate(to: item.link?.kind == .symlink ? item.url : resolved.url)
    } else if ArchiveFormat.isSupportedArchive(
      name: resolved.url.lastPathComponent, contentTypeIdentifier: resolved.contentType)
    {
      navigate(to: ArchiveURL.root(of: resolved.url))
    } else {
      WorkspaceService.open(resolved.url)
    }
  }

  /// The original is not there (as opposed to there but unreadable).
  nonisolated static func isMissing(_ error: Error) -> Bool {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError { return true }
    if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) { return true }
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== ns {
      return isMissing(underlying)
    }
    return false
  }

  /// What the link says now. A disk can go away after the folder was listed.
  private nonisolated static func currentLink(of item: FileItem) async -> LinkInfo? {
    let url = item.url
    let kind = item.link?.kind
    let read = try? await NetworkIO.run(timeout: NetworkIO.statTimeout, path: url.path) {
      kind == .alias
        ? LinkResolver.readAlias(at: url, fileSize: nil) : LinkResolver.resolveSymlink(at: url)
    }
    return read ?? item.link
  }

  /// Nil when the original is gone. Throws `FileSystemError.timedOut` when a server does not answer,
  /// and the real reason when the original is there but cannot be read.
  nonisolated static func resolveTarget(of item: FileItem) async throws -> ResolvedTarget? {
    guard let link = item.link else { return nil }
    let linkURL = item.url
    let probePath = link.targetURL?.path ?? linkURL.path
    return try await NetworkIO.run(timeout: NetworkIO.statTimeout, path: probePath) {
      let target: URL
      if link.kind == .alias {
        guard
          let resolved = try? URL(
            resolvingAliasFileAt: linkURL, options: [.withoutUI, .withoutMounting])
        else { return nil }
        target = resolved
      } else {
        guard let shown = link.targetURL else { return nil }
        target = shown
      }
      let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentTypeKey]
      let values: URLResourceValues
      do {
        values = try target.resourceValues(forKeys: keys)
      } catch {
        // Gone is a broken link; anything else (no permission) is the real reason.
        if isMissing(error) { return nil }
        throw error
      }
      return ResolvedTarget(
        url: target.standardizedFileURL, isFolder: values.isDirectory ?? false,
        isPackage: values.isPackage ?? false, contentType: values.contentType?.identifier)
    }
  }

  // MARK: Show Original

  /// The single selected link, when it has a target to show.
  var selectedLink: FileItem? {
    guard selection.count == 1, let item = selectedItems.first, let link = item.link, !link.isBroken
    else { return nil }
    return item
  }

  /// Show Original: the original, selected in its folder.
  func showOriginal(of item: FileItem) {
    guard let link = item.link else { return }
    if link.kind == .symlink, link.target != .remote, let target = link.targetURL {
      reveal(target)
      return
    }
    Task {
      await performMutation(title: String(localized: "Show Original"), changesFiles: false) {
        guard let resolved = try await Self.resolveTarget(of: item) else {
          self.brokenLink = BrokenLinkPrompt(item: item, link: await Self.currentLink(of: item))
          return
        }
        self.reveal(resolved.url)
      }
    }
  }

  // MARK: Creating aliases

  /// Aliases to `targets` in `folder` (Make Alias, Paste Alias, ⌘⌥-drop) —
  /// the only kind of link Ocelot creates (it survives a move of the target). One
  /// undoable step; the new aliases are selected when the pane shows `folder`.
  func createAliases(
    to targets: [URL], in folder: URL, title resource: LocalizedStringResource = "Make Alias"
  ) {
    createLinks(to: targets, in: folder, title: String(localized: resource)) { operations, url in
      try operations.createAlias(to: url, in: folder)
    }
  }

  func makeAliasesOfSelection() {
    createAliases(to: selectedURLs, in: currentURL)
  }

  /// Edit ▸ Paste Alias: aliases to whatever is on the pasteboard.
  func pasteAlias() {
    createAliases(to: clipboard.readFileURLs(), in: currentURL, title: "Paste Alias")
  }

  /// Symbolic links to `targets` in `folder`: one undoable step; the new
  /// links are selected when the pane shows `folder`.
  func createSymbolicLinks(to targets: [URL], in folder: URL) {
    let title = String(localized: "Paste as Symbolic Link")
    createLinks(to: targets, in: folder, title: title) { operations, url in
      try operations.createSymbolicLink(to: url, in: folder)
    }
  }

  /// One link per target, made off the main actor by `make`: one undoable
  /// step, the new links selected when the pane shows `folder`.
  private func createLinks(
    to targets: [URL], in folder: URL, title: String,
    make: @escaping @Sendable (FileOperations, URL) throws -> URL
  ) {
    let sources = targets.filter(\.isFileURL)
    guard !sources.isEmpty, folder.isFileURL else { return }
    Task {
      await performMutation(title: title) {
        let created = try await Task.detached(priority: .userInitiated) { () throws -> [URL] in
          let operations = FileOperations()
          return try sources.map { try make(operations, $0) }
        }.value
        self.undo.register(.create(title: title, created.map(CreatedRecord.disposable)))
        guard self.currentURL == folder.standardizedFileURL else {
          await self.didChangeFromTree(in: [folder])  // a drop or paste on a sidebar row
          return
        }
        await self.reloadAndWait()
        self.selection = Set(created.map(\.path))
      }
    }
  }

  /// Edit ▸ Paste as Symbolic Link: links to whatever is on the pasteboard.
  func pasteSymbolicLink() {
    createSymbolicLinks(to: clipboard.readFileURLs(), in: currentURL)
  }

  // MARK: Broken links, editing the target

  func trashBrokenLink(_ prompt: BrokenLinkPrompt) {
    brokenLink = nil
    selection = [prompt.item.id]
    trashSelection()
  }

  /// Properties ▸ Edit Link Target…: a symlink's target is edited as text,
  /// an alias gets a new original picked in an open panel.
  func beginEditingLinkTarget(_ item: FileItem) {
    brokenLink = nil
    guard let link = item.link, item.url.isFileURL else { return }
    switch link.kind {
    case .symlink:
      linkTargetEdit = LinkTargetEdit(item: item, text: link.rawTarget)
    case .alias:
      let start = link.targetURL?.deletingLastPathComponent() ?? currentURL
      Task {
        guard
          let original = await PanelService.chooseItem(
            title: String(localized: "Choose New Original"),
            prompt: String(localized: "Choose"), startingAt: start)
        else { return }
        commitAliasTarget(item, original: original)
      }
    }
  }

  /// Re-points an alias at `original`. Undo brings the old alias back from the Trash.
  func commitAliasTarget(_ item: FileItem, original: URL) {
    let alias = item.url
    let title = String(localized: "Edit Link")
    Task {
      await performMutation(title: title) {
        let result = try await Task.detached(priority: .userInitiated) {
          try FileOperations().retargetAlias(alias, to: original)
        }.value
        self.undo.register(
          .composite(
            title: title, [.trash([result.old]), .create(title: title, [.of(result.new)])]))
        await self.reloadAndWait()
        self.selection = [result.new.path]
      }
    }
  }

  /// Re-points the symlink as typed (relative stays relative). Undo brings
  /// the old link back from the Trash.
  func commitLinkTarget(_ edit: LinkTargetEdit) {
    linkTargetEdit = nil
    let text = edit.text.trimmingCharacters(in: .newlines)
    guard text != edit.item.link?.rawTarget else { return }
    let link = edit.item.url
    let title = String(localized: "Edit Link")
    Task {
      await performMutation(title: title) {
        let result = try await Task.detached(priority: .userInitiated) {
          try FileOperations().retarget(link, to: text)
        }.value
        self.undo.register(
          .composite(
            title: title, [.trash([result.old]), .create(title: title, [.of(result.new)])]))
        await self.reloadAndWait()
        self.selection = [result.new.path]
      }
    }
  }

  // MARK: Drops

  /// Where a drop onto `item` lands: a folder, or the folder a link points to.
  static func dropDestination(for item: FileItem) -> URL? {
    if item.isNavigable { return item.url }
    guard item.isLinkToFolder, let link = item.link else { return nil }
    return link.kind == .symlink ? item.url : link.targetURL
  }
}
