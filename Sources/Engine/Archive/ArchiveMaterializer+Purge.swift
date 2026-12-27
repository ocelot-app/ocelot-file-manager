import Foundation

/// The launch cleanup of extraction folders. A file an app saved there (it
/// was opened from the archive) is the user's work and exists nowhere else,
/// so the cleanup deletes only what extraction wrote and nobody changed
/// since. Whatever else a folder holds stays where it is, for macOS to clear
/// with the rest of the temporary folder: in the Trash it would be an item
/// the user never put there.
extension ArchiveMaterializer {
  static let extractedListExtension = "extracted"

  /// Beside each extraction folder: a line per extracted file with the size
  /// and date the run left it with, then its path in the folder.
  private func extractedList(forFolderNamed name: String) -> URL {
    root.appendingPathComponent(name + "." + Self.extractedListExtension)
  }

  /// A file missing from the list is only ever kept, so a list that cannot
  /// be written costs room on the disk, never a file.
  func listExtracted(_ files: [ArchiveEntry], in opened: ArchiveIndexCache.Opened) {
    var lines = ""
    for file in files {
      guard let state = Self.sizeAndDate(of: localURL(for: file, in: opened)) else { continue }
      lines += "\(state) \(file.path)\n"
    }
    guard !lines.isEmpty else { return }
    let list = extractedList(forFolderNamed: Self.folderName(for: opened))
    if !FSIdentity.exists(list) { FileManager.default.createFile(atPath: list.path, contents: nil) }
    guard let handle = try? FileHandle(forWritingTo: list) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data(lines.utf8))
  }

  /// "size seconds nanoseconds" of a regular file, nil for anything else.
  private static func sizeAndDate(of url: URL) -> String? {
    var status = stat()
    guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
    return "\(status.st_size) \(status.st_mtimespec.tv_sec) \(status.st_mtimespec.tv_nsec)"
  }

  /// Path in the folder → size and date; a file extracted again is listed
  /// again, and its last line counts.
  private static func extractedFiles(listedAt list: URL) -> [String: String] {
    guard let data = try? Data(contentsOf: list) else { return [:] }
    var files: [String: String] = [:]
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
      let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
      guard fields.count == 4 else { continue }
      files[String(fields[3])] = fields[0...2].joined(separator: " ")
    }
    return files
  }

  /// Launch-time cleanup of what nobody touched for `age`.
  public func purge(olderThan age: TimeInterval = TemporaryFolders.maxAge, now: Date = Date()) {
    let cutoff = now.addingTimeInterval(-age)
    let old = TemporaryFolders.untouched(in: root, olderThan: age, now: now)
    for folder in old where Self.isFolder(folder) {
      // A run that is filling the folder ends first, and then it is not old.
      Self.runs.serially(folder.path) {
        guard !TemporaryFolders.touched(folder, since: cutoff) else { return }
        retire(folder)
      }
    }
    let notes = [Self.runNoteExtension, Self.extractedListExtension]
    for note in old where notes.contains(note.pathExtension) && !Self.isFolder(note) {
      // Its folder is still in use: the note goes with the folder.
      guard !FSIdentity.exists(note.deletingPathExtension()) else { continue }
      try? FileManager.default.removeItem(at: note)
    }
  }

  private static func isFolder(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
  }

  /// What a file manager leaves in a folder it showed; nobody's work.
  private static let folderViewFile = ".DS_Store"

  private func retire(_ folder: URL) {
    let list = extractedList(forFolderNamed: folder.lastPathComponent)
    let listed = Self.extractedFiles(listedAt: list)
    let prefix = folder.path + "/"
    var subfolders: [URL] = []
    var removable: [URL] = []
    let walk = FileManager.default.enumerator(
      at: folder, includingPropertiesForKeys: [.isDirectoryKey])
    while let entry = walk?.nextObject() as? URL {
      if Self.isFolder(entry) {
        subfolders.append(entry)
      } else if entry.lastPathComponent == Self.folderViewFile {
        removable.append(entry)
      } else if entry.path.hasPrefix(prefix),
        let state = listed[String(entry.path.dropFirst(prefix.count))],
        state == Self.sizeAndDate(of: entry)
      {
        removable.append(entry)
      }
    }
    for file in removable { unlink(file.path) }
    // Deepest first; `rmdir` removes a folder only when it is empty.
    for subfolder in subfolders.reversed() { rmdir(subfolder.path) }
    // The list stays with a folder that stays: it goes once the folder has.
    if rmdir(folder.path) == 0 { try? FileManager.default.removeItem(at: list) }
  }
}
