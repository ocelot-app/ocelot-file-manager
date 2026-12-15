import Foundation

/// Wording shared by the Properties panel and its tests.
enum InfoPanelText {
  /// A folder's size line. While Properties count, the number already known
  /// stays (with "…") until the running total passes it — a recount starts
  /// from zero, and "Zero KB…, 64 KB…" under a known 2 GB reads as a bug.
  /// Without a known number the running total shows once it is above zero.
  /// A number the walk could not finish keeps its ">".
  @MainActor
  static func folderSize(known entry: FolderSizeCache.Entry?, counting: Bool, live: Int64?)
    -> String
  {
    if counting {
      let running = live ?? 0
      if let entry, entry.bytes >= running { return "\(sizeText(entry))…" }
      guard running > 0 else { return String(localized: "Calculating…") }
      return "\(Formatters.fileSize.string(fromByteCount: running))…"
    }
    guard let entry else { return String(localized: "Calculating…") }
    return String(localized: "\(sizeText(entry)) · \(entry.files) files")
  }

  @MainActor
  private static func sizeText(_ entry: FolderSizeCache.Entry) -> String {
    let text = Formatters.fileSize.string(fromByteCount: entry.bytes)
    return entry.complete ? text : String(localized: "> \(text)")
  }

  /// Archives say so, with their format ("Archive (ZIP)"), instead of the
  /// system kind; links show their target's kind plus what they are.
  static func kind(of item: FileItem) -> String {
    if item.isArchive { return archiveKind(name: item.name) }
    if let link = item.link {
      return String(localized: "\(item.kindDescription) — \(linkType(link))")
    }
    return item.kindDescription
  }

  static func archiveKind(name: String) -> String {
    String(localized: "Archive (\(ArchiveFormat.displayName(forName: name)))")
  }

  static func linkType(_ link: LinkInfo) -> String {
    link.kind == .alias ? String(localized: "Alias") : String(localized: "Symbolic link")
  }

  /// The current location when nothing is selected: inside an archive the root
  /// is the archive itself, a folder inside it says which archive it is in.
  static func locationKind(of url: URL) -> String? {
    guard let location = ArchiveURL.location(of: url) else { return nil }
    let archiveName = location.archiveFile.lastPathComponent
    if location.isRoot { return String(localized: "\(archiveKind(name: archiveName)), read-only") }
    return String(localized: "Folder in “\(NameDirection.isolated(archiveName))”, read-only")
  }
}
