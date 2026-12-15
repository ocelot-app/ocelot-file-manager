import Foundation

/// A plugin's files as one SHA-256, computed by the host: what a plugin says
/// about itself cannot be trusted. The consent records it (PLUGINS.md §4), so
/// files changed since the user turned a plugin on do not run until they turn
/// it on again.
///
/// It covers what Install Plugin… keeps — hidden names, Finder's `.DS_Store`
/// among them, are not part of a plugin — and the entry always. A link is
/// recorded by where it points and never followed. A folder over the
/// installer's limits is refused, which also bounds the time one hash takes.
/// Blocking file reads: call it off the main actor.
enum PluginContentFingerprint {
  static func compute(folder: URL, entry: String) throws -> String {
    var walk = Walk(entry: entry)
    try walk.visit(folder, path: [])
    return SigV4.hex(SigV4.sha256(walk.records))
  }

  private struct Walk {
    let entry: String
    /// One record per item, fields ended by NUL, which no file name holds,
    /// so two different trees can never produce the same bytes.
    var records = Data()
    var files = 0
    var bytes: Int64 = 0

    init(entry: String) { self.entry = entry }

    mutating func visit(_ folder: URL, path: [String]) throws {
      let children = try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: Array(Self.keys))
      // Sorted, so the listing order of the disk never changes the hash.
      let sorted = children.sorted { $0.lastPathComponent < $1.lastPathComponent }
      for child in sorted {
        try Task.checkCancellation()
        let childPath = path + [child.lastPathComponent]
        let shown = childPath.joined(separator: "/")
        guard PluginInstaller.keeps(shown) || shown == entry else { continue }
        guard childPath.count <= PluginInstaller.maxDepth else {
          throw PluginInstaller.Failure.tooDeep(shown)
        }
        try record(child, shown: shown, path: childPath)
      }
    }

    private static let keys: Set<URLResourceKey> = [
      .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]

    private mutating func record(_ item: URL, shown: String, path: [String]) throws {
      let values = try item.resourceValues(forKeys: Self.keys)
      if values.isSymbolicLink == true {
        try count(bytes: 0)
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: item.path)
        append(["l", shown, target])
      } else if values.isDirectory == true {
        append(["d", shown])
        try visit(item, path: path)
      } else if values.isRegularFile == true {
        var info = stat()
        guard lstat(item.path, &info) == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try count(bytes: Int64(info.st_size))
        let executable = info.st_mode & S_IXUSR != 0 ? "x" : "-"
        // Opened without following a link and checked after opening: a file
        // swapped for a link or a FIFO since the listing is refused.
        let digest = try DuplicateScanner.sha256(of: item, bytes: Int64(info.st_size))
        append(["f", shown, executable, digest])
      } else {
        throw PluginInstaller.Failure.unsupported(shown)
      }
    }

    private mutating func count(bytes size: Int64) throws {
      files += 1
      bytes += size
      guard files <= PluginInstaller.maxFiles else { throw PluginInstaller.Failure.tooManyFiles }
      guard bytes <= PluginInstaller.maxBytes else { throw PluginInstaller.Failure.tooLarge }
    }

    private mutating func append(_ fields: [String]) {
      for field in fields {
        records.append(Data(field.utf8))
        records.append(0)
      }
    }
  }
}
