import Foundation

/// The directory tree of one archive, built once from the raw entries.
/// Every path is normalized and checked here, so the readers and the provider
/// never see a name that could escape the extraction folder.
public struct ArchiveIndex: Sendable {
  /// Accepted entries (files and directories, implied directories included), sorted by path.
  public let entries: [ArchiveEntry]
  /// The names of entries dropped because they lead out of the archive or
  /// cannot name a file: whoever extracts the archive says so.
  public let rejectedNames: [String]
  public let totalSize: Int64
  public let hasEncryptedEntries: Bool

  private let children: [String: [ArchiveEntry]]
  private let byPath: [String: ArchiveEntry]

  public init(rawEntries: [ArchiveEntry]) {
    var byPath: [String: ArchiveEntry] = [:]
    var rejected: [String] = []
    for raw in rawEntries {
      guard let normalized = Self.normalize(raw.path) else {
        rejected.append(raw.path)
        continue
      }
      let isDirectory = raw.isDirectory || raw.path.hasSuffix("/")
      let entry = raw.with(path: normalized, isDirectory: isDirectory)
      // Duplicate names: the first entry of a kind wins; a directory beats a
      // file of the same name because children need somewhere to hang.
      if let existing = byPath[normalized] {
        let fileLosesToDirectory = !existing.isDirectory && entry.isDirectory
        if !fileLosesToDirectory { continue }
      }
      byPath[normalized] = entry
    }
    // Implied directories: "a/b/c.txt" makes "a" and "a/b" exist even without entries.
    for entry in Array(byPath.values) {
      var components = entry.path.split(separator: "/").dropLast()
      while !components.isEmpty {
        let dir = components.joined(separator: "/")
        if byPath[dir] == nil {
          byPath[dir] = ArchiveEntry(
            path: dir, isDirectory: true, size: 0, modified: nil, locator: entry.locator)
        } else if byPath[dir]?.isDirectory == false {
          // A file and a directory with the same name: the directory wins (children need it).
          byPath[dir] = byPath[dir]?.with(path: dir, isDirectory: true)
        }
        components = components.dropLast()
      }
    }
    let all = byPath.values.sorted { $0.path < $1.path }
    var children: [String: [ArchiveEntry]] = [:]
    for entry in all { children[entry.parentPath, default: []].append(entry) }
    self.entries = all
    self.rejectedNames = rejected
    self.children = children
    self.byPath = byPath
    self.totalSize = ArchiveEntry.totalFileSize(of: all)
    self.hasEncryptedEntries = all.contains(where: \.isEncrypted)
  }

  /// Direct children of an inner directory ("" = root); nil when it does not exist.
  public func list(_ innerPath: String) -> [ArchiveEntry]? {
    if !innerPath.isEmpty, byPath[innerPath]?.isDirectory != true { return nil }
    return children[innerPath] ?? []
  }

  public func entry(at innerPath: String) -> ArchiveEntry? {
    innerPath.isEmpty ? nil : byPath[innerPath]
  }

  /// Everything under a directory (files and directories, any depth), sorted by path.
  public func subtree(of innerPath: String) -> [ArchiveEntry] {
    if innerPath.isEmpty { return entries }
    let prefix = innerPath + "/"
    return entries.filter { $0.path.hasPrefix(prefix) }
  }

  /// `./a//b\\c/` → `a/b/c`, and `/a/b` → `a/b`: an absolute path loses its
  /// root, as in the system's tools, so a backup made with full paths comes
  /// out inside the extraction folder. Nil for anything that could leave that
  /// folder or cannot be a file name: `..` components, NUL, empty.
  public static func normalize(_ raw: String) -> String? {
    if raw.contains("\0") { return nil }
    let slashed = raw.replacingOccurrences(of: "\\", with: "/")
    var components: [Substring] = []
    for component in slashed.split(separator: "/", omittingEmptySubsequences: true) {
      if component == "." { continue }
      if component == ".." { return nil }
      components.append(component)
    }
    guard !components.isEmpty else { return nil }
    return components.joined(separator: "/")
  }
}
