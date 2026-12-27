import Foundation

/// The rows' subjects: what a row's menu and Properties are about.
extension SidebarModel {
  /// `url` as a subject before anything was read of it: a root, a bookmark
  /// or a place, which no listing describes.
  func subject(at url: URL, name: String, role: TreeSubject.Role) -> TreeSubject {
    let item = FileItem(url: url, name: name, isDirectory: true)
    return current(TreeSubject(item: item, entry: url, role: role))
  }

  /// `tree`: the root of the branch that the row is in.
  func subject(for node: TreeNode, in tree: TreeNode.ID, role: TreeSubject.Role) -> TreeSubject {
    var row =
      node.item.map { current(TreeSubject(item: $0, entry: node.url, role: role)) }
      ?? subject(at: node.url, name: node.name, role: role)
    row.tree = tree
    return row
  }

  /// `subject` with what was last read of its item.
  func current(_ subject: TreeSubject) -> TreeSubject {
    guard let known = rowFacts[subject.item.id] else { return subject }
    var read = TreeSubject(
      item: known.item, entry: subject.entry, role: subject.role, facts: known.facts)
    read.tree = subject.tree
    return read
  }

  /// The pointer reached a row: its menu may open next. A folder macOS asks
  /// about before showing it, and a share, are read only once their contents
  /// were listed: pointing at a row must raise no question and wait for no server.
  func pointerEntered(_ subject: TreeSubject, wasListed: Bool) {
    let url = subject.item.url
    guard url.isFileURL, subject.role != .list else { return }
    let asksFirst = !ProtectedFolders.readsTags(
      of: url.lastPathComponent, in: url.deletingLastPathComponent().standardizedFileURL.path,
      home: StandardLocations.home.path)
    guard wasListed || !(asksFirst || MountTable.shared.isNetwork(url)) else { return }
    readFacts(of: subject)
  }

  /// Reads the item again, off the main actor; what it answers replaces the
  /// facts, and an item that is gone loses them.
  @discardableResult
  func readFacts(of subject: TreeSubject) -> Task<Void, Never> {
    let id = subject.item.id
    factsGeneration += 1
    let generation = factsGeneration
    newestFactsRead[id] = generation
    return Task { [weak self] in
      let read = await TreeFactsReader.read(subject)
      guard let self, self.newestFactsRead[id] == generation else { return }
      self.newestFactsRead[id] = nil
      if self.rowFacts.count >= Self.maxRowFacts { self.rowFacts = [:] }
      self.rowFacts[id] = read.map {
        RowFacts(item: $0.item, entry: subject.entry, facts: $0.facts)
      }
    }
  }

  /// Permissions or flags of `urls` were changed: a hidden folder leaves the tree.
  func attributesChanged(at urls: [URL]) async {
    relist(Set(urls.map { $0.deletingLastPathComponent() }))
    await refreshFacts(at: urls)
  }

  /// Tags or attributes of `urls` were changed: rows known by now are read again.
  func refreshFacts(at urls: [URL]) async {
    for url in urls {
      guard let known = rowFacts[url.path] else { continue }
      let subject = TreeSubject(item: known.item, entry: known.entry, role: .item)
      await readFacts(of: subject).value
    }
  }

  /// Facts are small, but a session can point at any number of rows.
  private static let maxRowFacts = 500

  struct RowFacts: Equatable {
    let item: FileItem
    /// Where entering the row leads: Paste asks whether that folder takes items.
    let entry: URL
    let facts: TreeSubject.Facts
  }
}
