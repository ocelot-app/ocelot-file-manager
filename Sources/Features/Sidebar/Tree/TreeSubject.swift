import Foundation

/// What a command from a sidebar row's menu works on. It is never the pane's
/// selection: the row may be anywhere on the disk while the pane shows
/// another folder, search results, an archive or a server.
struct TreeSubject: Equatable, Sendable {
  /// What the row stands for; decides which commands its menu may offer.
  enum Role: Sendable, CaseIterable {
    /// An ordinary item of the tree.
    case item
    /// A row of Favorites: Move to Trash there would read as removing the row.
    case bookmark
    /// A disk, Home, a cloud root or a folder the system needs.
    case system
    /// The Trash: an item gets there by Move to Trash, which can be undone,
    /// so nothing is pasted into it.
    case trash
    /// Recents, Shared, AirDrop: a list, not a folder.
    case list

    /// The few commands a place that is no ordinary folder has; every other
    /// role leaves the answer to the command.
    func offers(_ id: CommandID) -> Bool {
      let opening: Set<CommandID> = [.open, .openInNewTab, .openInNewWindow]
      switch self {
      case .item, .bookmark, .system: return true
      case .trash: return opening.contains(id) || id == .getInfo
      case .list: return opening.contains(id)
      }
    }
  }

  /// The thing in the tree itself. For a link or an alias that is the link,
  /// for an archive the archive file: whatever changes an item uses this.
  let item: FileItem
  /// Where entering the row leads (an alias → its original, an archive → its
  /// inside): Open and Paste use this, and nothing that changes the item.
  let entry: URL
  let role: Role
  /// Read off the main actor when the pointer reaches the row; until then the
  /// menu assumes the common case and the command itself reports a refusal.
  var facts: Facts?

  struct Facts: Equatable, Sendable {
    /// The folder holding the item takes new entries (Compress, Make Alias).
    var holderWritable = true
    /// The row's own folder takes new entries (Paste).
    var entryWritable = true
    /// The item's tags; nil when they could not be read.
    var tags: [String]?
  }

  /// The root whose branch the row is in, for a row of the tree: Home and
  /// the startup disk both reach the same folders, and a name is typed in one row.
  var tree: TreeNode.ID?

  init(item: FileItem, entry: URL, role: Role, facts: Facts? = nil) {
    self.item = item
    self.entry = entry
    // A folder the system needs is one wherever its row is, but a bookmark of
    // it stays a bookmark (it can be removed from Favorites).
    let isProtected =
      EssentialFolders.listedRefusal(of: [(url: item.url, isLink: item.isSymlink)]) != nil
    self.role = role == .item && isProtected ? .system : role
    self.facts = facts
  }

  /// The folder holding the item; nil at the top of the file system, where
  /// nothing can be put beside it.
  var holder: URL? {
    let url = item.url.standardizedFileURL
    guard item.url.isFileURL, url.path != "/" else { return nil }
    return url.deletingLastPathComponent().standardizedFileURL
  }

  /// A real item on a disk, not an entry of an archive.
  var isOnDisk: Bool { item.url.isFileURL }
  var isStartupDisk: Bool { isOnDisk && item.url.standardizedFileURL.path == "/" }
  /// Rename, Cut and Move to Trash are offered for ordinary items alone.
  var mayGo: Bool { role == .item && isOnDisk }
  /// The top of the startup disk is read-only on every Mac: known without asking.
  var holderTakesItems: Bool {
    guard let holder, holder.path != "/" else { return false }
    return facts?.holderWritable ?? true
  }
  /// Tags are attributes of files on a disk; the startup disk's top cannot take any.
  var takesTags: Bool {
    isOnDisk && !isStartupDisk && role != .trash && role != .list
  }
  var entryTakesItems: Bool { entry.isFileURL && (facts?.entryWritable ?? true) }
}

/// Reads what a row's menu needs to know about its item, off the main actor.
enum TreeFactsReader {
  /// `item` as it is on disk now, and its facts. Nil when the item is gone,
  /// does not answer in time, or is not on a disk.
  static func read(_ subject: TreeSubject) async -> (item: FileItem, facts: TreeSubject.Facts)? {
    guard subject.isOnDisk else { return nil }
    let url = subject.item.url
    let entry = subject.entry
    let holder = subject.holder
    let result = try? await NetworkIO.run(timeout: NetworkIO.statTimeout, path: url.path) {
      () -> (item: FileItem, facts: TreeSubject.Facts) in
      var fresh = url
      fresh.removeAllCachedResourceValues()
      let values = try fresh.resourceValues(forKeys: Set(DirectoryLoader.resourceKeys))
      let facts = TreeSubject.Facts(
        holderWritable: holder.map(FSAccess.isWritableDirectory) ?? false,
        entryWritable: entry.isFileURL && FSAccess.isWritableDirectory(entry),
        tags: try? TagService.read(fresh))
      let item = DirectoryLoader.item(url, values: values).withTags(facts.tags ?? [])
      return (item, facts)
    }
    return result
  }
}
