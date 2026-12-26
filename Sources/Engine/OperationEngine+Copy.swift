import Foundation

/// The copy itself: a folder is walked here, entry by entry, so the bar
/// moves and Cancel stops inside it; a file, a link or a package is one call
/// to `FileCopier`.
extension OperationEngine {
  /// Recursive copy so progress and cancellation work inside big folders.
  /// Packages and files copy atomically. The top-level target is recorded as
  /// created even when cancelled midway — undo then trashes the partial copy.
  func copyTree(_ source: URL, to target: URL, state: inout RunState) throws {
    guard !SpecialFile.isSpecial(source) else {
      throw SpecialFile.NotCopied(name: source.lastPathComponent)
    }
    let values = try source.resourceValues(forKeys: Self.copyKeys)
    let isPlainDir = (values.isDirectory ?? false) && !(values.isPackage ?? false)
    guard isPlainDir else {
      try state.copied?.note(source, isPackage: values.isPackage ?? false, copy: target)
      try copyLeaf(source, to: target, values: values, state: &state)
      state.record.didCreate(.of(target))
      state.advance()
      return
    }
    try copyFolder(source, to: target, isTopLevel: true, state: &state)
  }

  /// A folder is created empty, filled, and only then given its own
  /// attributes (tags, icon, comments, ACL, mode, dates): filling it would
  /// move its dates, and a read-only mode would keep the contents out.
  /// Only the top level is recorded as created: Undo trashes it whole.
  private func copyFolder(
    _ source: URL, to target: URL, isTopLevel: Bool, state: inout RunState
  ) throws {
    try state.copied?.note(source, isPackage: false, copy: target)
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    if isTopLevel { state.record.didCreate(.of(target)) }
    state.advance()
    try copyChildren(of: source, into: target, state: &state)
    guard !state.record.cancelled else { return }
    do {
      try copier.copyFolderAttributes(source, to: target)
    } catch {
      let reason = (error as NSError).localizedDescription
      state.report(
        source, String(localized: "Copied without some of the folder’s attributes: \(reason)"))
    }
  }

  private static let copyKeys: Set<URLResourceKey> = [
    .isDirectoryKey, .isPackageKey, .isRegularFileKey, .fileSizeKey,
  ]

  /// A file or link copies through FileCopier, which reports its bytes and
  /// stops on Cancel inside it. A package does too on its way to another
  /// volume; on its own volume it is cloned at once and needs no bar.
  private func copyLeaf(
    _ source: URL, to target: URL, values: URLResourceValues, state: inout RunState
  ) throws {
    if values.isPackage ?? false {
      // The clone FileManager makes stops at a pipe and leaves half a package;
      // the tree copy passes over it.
      if FSIdentity.sameVolume(source, target.deletingLastPathComponent()),
        try SpecialFile.first(in: [source]) == nil
      {
        try fm.copyItem(at: source, to: target)
        return
      }
      let passedOver = try copier.copyPackage(
        source, to: target, progress: state.packageReporter())
      for special in passedOver { state.reportLeftOut(special) }
      return
    }
    let size = (values.isRegularFile ?? false) ? Int64(values.fileSize ?? 0) : 0
    try copier.copy(
      source, to: target, size: size, progress: state.bytesReporter(fileSize: size))
  }

  /// A folder's entries under the folder's own path: FileManager hands back
  /// canonical URLs (`/private/var` for `/var`), and the records must name
  /// the paths the panes show, or Undo and reloads look elsewhere.
  func entries(of folder: URL) throws -> [URL] {
    try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
      .map { entry in
        let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        return folder.appendingPathComponent(entry.lastPathComponent, isDirectory: isDir)
      }
  }

  private func copyChildren(of source: URL, into target: URL, state: inout RunState) throws {
    for child in try entries(of: source) {
      if Task.isCancelled {
        state.record.cancelled = true
        return
      }
      let childTarget = target.appendingPathComponent(child.lastPathComponent)
      let values = try child.resourceValues(forKeys: Self.copyKeys)
      state.begin(child.lastPathComponent)
      // Left out and reported; the rest of the folder still copies. In a move
      // to another volume it stays in the original, which then stays too.
      if SpecialFile.isSpecial(child) {
        state.reportLeftOut(child)
        state.advance()
        continue
      }
      if (values.isDirectory ?? false) && !(values.isPackage ?? false) {
        try copyFolder(child, to: childTarget, isTopLevel: false, state: &state)
        if state.record.cancelled { return }
      } else {
        try state.copied?.note(child, isPackage: values.isPackage ?? false, copy: childTarget)
        try copyLeaf(child, to: childTarget, values: values, state: &state)
        state.advance()
      }
    }
  }
}
