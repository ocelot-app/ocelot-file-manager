import Foundation

/// Extract to Here and Extract All…: the whole archive straight into the
/// folder made for it on the destination disk. Written once, where it is
/// asked for: nothing is staged on the startup disk first, so an external
/// disk needs no room on the Mac and the time of a second copy is saved.
extension ArchiveMaterializer {
  /// `folder` is new and empty; it stays the caller's to keep or remove.
  /// A failed or cancelled run removes what it wrote there, so a half
  /// extraction never passes for a whole one. Returns what the archive holds
  /// and the folder does not: links and devices, and names not safe to use.
  @discardableResult
  public func extractAll(
    from opened: ArchiveIndexCache.Opened, into folder: URL, password: String?,
    progress: (_ done: Int64, _ total: Int64) -> Void = { _, _ in }
  ) throws -> LeftOutItems {
    let entries = opened.index.entries
    let files = entries.filter { !$0.isDirectory && $0.special == nil }
    let folders = entries.filter(\.isDirectory)
    try Self.checkNamesAreDistinctOnDisk(files, folders: folders)
    let total = ArchiveEntry.totalFileSize(of: files)
    var done: Int64 = 0
    progress(0, total)
    try opened.checkIsSameFile()
    do {
      for entry in folders {
        try FileManager.default.createDirectory(
          at: folder.appendingPathComponent(entry.path, isDirectory: true),
          withIntermediateDirectories: true)
      }
      try opened.reader.extractAll(
        files, into: folder, password: password,
        progress: { bytes in
          done += bytes
          progress(done, total)
        })
      try opened.checkIsSameFile()  // written anew while it was read
      try applyOrigin(files: files, folders: folders, under: folder, archive: opened.archiveFile)
    } catch {
      Self.removeExtracted(entries, from: folder)
      throw error
    }
    for file in files { Self.stamp(folder.appendingPathComponent(file.path), for: file) }
    var leftOut = LeftOutItems(among: entries)
    leftOut.unsafeNames = opened.index.rejectedNames
    return leftOut
  }

  /// Only the archive's own top-level names: the folder was empty, and
  /// anything else in it now is not this run's to remove.
  static func removeExtracted(_ entries: [ArchiveEntry], from folder: URL) {
    let topLevel = Set(entries.compactMap { $0.path.split(separator: "/").first })
    for name in topLevel {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(String(name)))
    }
  }
}
