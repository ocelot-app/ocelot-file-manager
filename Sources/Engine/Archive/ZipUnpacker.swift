import Foundation

/// Unpacks a whole zip into an empty folder when what comes out is going to
/// run (a plugin). Browsing an archive skips entries it cannot show; here a
/// skipped file would leave a broken install, so every doubtful entry fails
/// the whole unpack and names itself. The declared sizes are a hard bound
/// (no 4 GB wrapping), so the limits hold whatever the headers claim.
public enum ZipUnpacker {
  public struct Limits: Sendable {
    public var maxFiles: Int
    public var maxBytes: Int64
    /// Path components below the destination folder.
    public var maxDepth: Int

    public init(maxFiles: Int, maxBytes: Int64, maxDepth: Int) {
      self.maxFiles = maxFiles
      self.maxBytes = maxBytes
      self.maxDepth = maxDepth
    }
  }

  public enum Failure: Error, Equatable, Sendable {
    case notZip
    case unsafeName(String)
    case link(String)
    case encrypted(String)
    case unsupported(String)
    case sameName(String, String)
    case tooManyFiles(limit: Int)
    case tooLarge(limit: Int64)
    case tooDeep(String)
  }

  /// `keeps` sees each normalized path and leaves out what is not wanted
  /// (`__MACOSX`, `.DS_Store`): left out, not refused. Files come out
  /// `rw-r--r--`, or `rwxr-xr-x` when the archive marks them executable;
  /// setuid, setgid and sticky bits never survive. The archive's quarantine
  /// mark goes onto everything unpacked: a file from the internet stays one,
  /// and Gatekeeper still checks an executable among them.
  public static func unpack(
    _ archive: URL, into folder: URL, limits: Limits, keeps: (String) -> Bool
  ) throws {
    guard try ArchiveFormat.detect(fileURL: archive) == .zip else { throw Failure.notZip }
    var reader = try ZipReader(fileURL: archive)
    reader.allowsWrappedSizes = false
    let entries = try checkedEntries(try reader.readEntries(), limits: limits, keeps: keeps)
    let fm = FileManager.default
    for entry in entries {
      try Task.checkCancellation()
      let target = folder.appendingPathComponent(entry.path, isDirectory: entry.isDirectory)
      if entry.isDirectory {
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: Self.folderMode], ofItemAtPath: target.path)
      } else {
        try reader.extract(entry, to: target, password: nil, progress: { _ in })
        let mode = entry.isExecutable ? Self.executableMode : Self.fileMode
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
      }
    }
    if let quarantine = try QuarantineMark.properties(of: archive) {
      try mark(folder, quarantine: quarantine)
    }
  }

  static let fileMode = 0o644
  static let executableMode = 0o755
  static let folderMode = 0o755
  static let ownerExecute = 0o100

  /// The entries to unpack, with normalized paths, after every check: a
  /// failure here leaves nothing on disk.
  static func checkedEntries(
    _ raw: [ArchiveEntry], limits: Limits, keeps: (String) -> Bool
  ) throws -> [ArchiveEntry] {
    var kept: [ArchiveEntry] = []
    var folders: Set<String> = []
    var budget = Budget(limits: limits)
    for entry in raw {
      let isAbsolute = entry.path.hasPrefix("/") || entry.path.hasPrefix("\\")
      guard !isAbsolute, let path = ArchiveIndex.normalize(entry.path) else {
        throw Failure.unsafeName(entry.path)
      }
      guard keeps(path) else { continue }
      if entry.isSymbolicLink { throw Failure.link(path) }
      if path.split(separator: "/").count > limits.maxDepth { throw Failure.tooDeep(path) }
      let isDirectory = entry.isDirectory || entry.path.hasSuffix("/")
      if isDirectory {
        // Writers may list a folder twice; it is one folder, not a clash.
        guard folders.insert(path).inserted else { continue }
      } else {
        try budget.admit(entry, at: path)
      }
      kept.append(entry.with(path: path, isDirectory: isDirectory))
    }
    if let clash = FileNameKey.firstClash(in: kept.map(\.path)) {
      throw Failure.sameName(clash.first, clash.second)
    }
    return kept
  }

  /// Counts files and declared bytes against the limits.
  private struct Budget {
    let limits: Limits
    var files = 0
    var bytes: Int64 = 0

    mutating func admit(_ entry: ArchiveEntry, at path: String) throws {
      if entry.isEncrypted { throw Failure.encrypted(path) }
      guard entry.isExtractable else { throw Failure.unsupported(path) }
      files += 1
      guard files <= limits.maxFiles else { throw Failure.tooManyFiles(limit: limits.maxFiles) }
      let (sum, overflowed) = bytes.addingReportingOverflow(entry.size)
      guard !overflowed, sum <= limits.maxBytes else {
        throw Failure.tooLarge(limit: limits.maxBytes)
      }
      bytes = sum
    }
  }

  /// Every item under `folder`, folders made on the way included.
  private static func mark(_ folder: URL, quarantine: [String: Any]) throws {
    let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    while let item = items?.nextObject() as? URL {
      try QuarantineMark.put(quarantine, on: item)
    }
  }
}

extension ZipUnpacker.Failure: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .notZip:
      return String(localized: "The file is not a zip archive.")
    case .unsafeName(let path):
      return String(
        localized:
          "The archive names a file outside its own folder: “\(NameDirection.isolated(path))”.")
    case .link(let path):
      return String(localized: "The archive holds a link: “\(NameDirection.isolated(path))”.")
    case .encrypted(let path):
      return String(
        localized: "The archive is protected with a password: “\(NameDirection.isolated(path))”.")
    case .unsupported(let path):
      return String(
        localized:
          "The archive holds an item that cannot be unpacked: “\(NameDirection.isolated(path))”.")
    case .sameName(let first, let second):
      return String(
        localized:
          "“\(NameDirection.isolated(first))” and “\(NameDirection.isolated(second))” would be the same file on a Mac."
      )
    case .tooManyFiles(let limit):
      return String(localized: "The archive holds more than \(limit) files.")
    case .tooLarge(let limit):
      let size = ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)
      return String(localized: "The archive unpacks to more than \(size).")
    case .tooDeep(let path):
      return String(
        localized: "The archive nests folders too deeply: “\(NameDirection.isolated(path))”.")
    }
  }
}
