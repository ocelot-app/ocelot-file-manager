import Foundation
import UniformTypeIdentifiers

/// The `archive` scheme: read-only listings of zip/tar/7z/… contents. The
/// first provider that is not the local disk, so every seam a remote provider
/// will need (`localCopy`, unsupported mutations) is exercised here.
public struct ArchiveProvider: FileSystemProvider {
  public let scheme = ArchiveURL.scheme

  private let cache: ArchiveIndexCache
  private let passwords: ArchivePasswords
  private let materializer: ArchiveMaterializer

  public init(
    cache: ArchiveIndexCache = .shared, passwords: ArchivePasswords = .shared,
    materializer: ArchiveMaterializer = ArchiveMaterializer()
  ) {
    self.cache = cache
    self.passwords = passwords
    self.materializer = materializer
  }

  // MARK: Listing

  public func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] {
    let location = try Self.location(directory)
    let opened = try await Self.offMain { try cache.open(location.archiveFile) }
    guard let children = opened.index.list(location.innerPath) else {
      throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: directory.path])
    }
    return
      children
      .map { Self.item(for: $0, in: location) }
      .filter { includeHidden || !$0.isHidden }
  }

  public static func item(for entry: ArchiveEntry, in location: ArchiveURL.Location) -> FileItem {
    let url = ArchiveURL.child(of: location, innerPath: entry.path)
    let type =
      entry.isDirectory
      ? nil : UTType(filenameExtension: (entry.name as NSString).pathExtension)?.identifier
    return FileItem(
      url: url, name: entry.name, isDirectory: entry.isDirectory, isHidden: Self.isHidden(entry),
      size: entry.isDirectory ? nil : entry.size, modified: entry.modified,
      contentTypeIdentifier: type)
  }

  /// Dot-files, and the `__MACOSX` resource-fork folder the system's Archive
  /// Utility writes (it is bookkeeping, not content), are hidden by default.
  static func isHidden(_ entry: ArchiveEntry) -> Bool {
    entry.name.hasPrefix(".") || entry.path == "__MACOSX" || entry.path.hasPrefix("__MACOSX/")
  }

  /// Table of contents of an archive file (for search and the sidebar tree).
  public func open(_ archiveFile: URL) async throws -> ArchiveIndexCache.Opened {
    try await Self.offMain { try cache.open(archiveFile) }
  }

  // MARK: Mutations: none

  public func rename(_ url: URL, to name: String) async throws -> URL { throw Self.readOnly }
  public func trash(_ urls: [URL]) async throws -> [TrashRecord] { throw Self.readOnly }
  public func deletePermanently(_ urls: [URL]) async throws { throw Self.readOnly }
  public func createFolder(in dir: URL, name: String) async throws -> URL { throw Self.readOnly }
  public func createFile(in dir: URL, name: String, contents: Data) async throws -> URL {
    throw Self.readOnly
  }
  public func copy(_ sources: [URL], into dir: URL) async throws -> [URL] { throw Self.readOnly }
  public func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] {
    throw Self.readOnly
  }

  private static let readOnly = FileSystemError.unsupported(
    String(localized: "Archives are read-only."))

  // MARK: Materializing

  public func localCopy(_ url: URL) async throws -> LocalCopy {
    let left = LeftOutBox()
    let local = try await materialize([url], leftOut: { left.items = $0 }).first ?? url
    return LocalCopy(url: local, leftOut: left.items)
  }

  /// Extracts entries (subtrees for directories) into the temp folder and
  /// returns the local URLs. Throws `.passwordRequired` for a protected zip
  /// without a stored password and `.encryptedUnsupported` for 7z/rar.
  /// `keptEdits` hears, once, where extractions an app had changed were
  /// moved (ArchiveMaterializer), and `leftOut` what the folders among
  /// `urls` hold that could not be extracted; neither is called for nothing.
  public func materialize(
    _ urls: [URL], progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in },
    keptEdits: @escaping @Sendable ([URL]) -> Void = { _ in },
    leftOut: @escaping @Sendable (LeftOutItems) -> Void = { _ in }
  ) async throws -> [URL] {
    guard let first = urls.first else { return [] }
    let archive = try Self.location(first).archiveFile
    let locations = try urls.map { url in
      let location = try Self.location(url)
      guard location.archiveFile.standardizedFileURL == archive.standardizedFileURL else {
        throw FileSystemError.unsupported(
          String(localized: "Items from different archives cannot be extracted together."))
      }
      return location
    }
    let password = passwords.password(for: archive)
    return try await Self.offMain {
      // The entries come from the listing they are extracted with: the
      // archive may be written anew at any moment, and offsets of another
      // listing lead to other bytes.
      let opened = try cache.open(archive)
      let entries = try locations.map { try Self.entry(at: $0, in: opened) }
      var kept: [URL] = []
      defer { if !kept.isEmpty { keptEdits(kept) } }
      return try Self.reportingPasswords(of: archive) {
        try materializer.materialize(
          entries, from: opened, password: password, progress: progress,
          keptEdit: { kept.append($0) }, leftOut: leftOut)
      }
    }
  }

  private static func entry(
    at location: ArchiveURL.Location, in opened: ArchiveIndexCache.Opened
  ) throws -> ArchiveEntry {
    if location.isRoot {
      return ArchiveEntry(
        path: "", isDirectory: true, size: 0, modified: nil, locator: .tar(dataOffset: 0))
    }
    guard let entry = opened.index.entry(at: location.innerPath) else {
      throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: location.innerPath])
    }
    return entry
  }

  /// The whole archive into `folder`, a new empty folder on any disk
  /// (ArchiveMaterializer+Extract); what a failed run wrote is removed.
  /// Returns what stayed in the archive.
  @discardableResult
  public func extractAll(
    _ archiveFile: URL, into folder: URL,
    progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
  ) async throws -> LeftOutItems {
    let password = passwords.password(for: archiveFile)
    return try await Self.offMain {
      let opened = try cache.open(archiveFile)
      return try Self.reportingPasswords(of: archiveFile) {
        try materializer.extractAll(
          from: opened, into: folder, password: password, progress: progress)
      }
    }
  }

  /// A reader's password errors, as the pane asks for a password.
  private static func reportingPasswords<T>(of archive: URL, _ work: () throws -> T) throws -> T {
    do {
      return try work()
    } catch ArchiveReadError.passwordRequired {
      throw FileSystemError.passwordRequired(path: archive.path)
    } catch ArchiveReadError.wrongPassword {
      throw FileSystemError.passwordRequired(path: archive.path)
    } catch ArchiveReadError.encryptedUnsupported {
      throw FileSystemError.encryptedUnsupported(path: archive.path)
    }
  }

  /// What extracting `urls` writes: file sizes and every file and folder,
  /// for `SpaceCheck`.
  public func extractionNeed(of urls: [URL]) async throws -> SpaceNeed {
    var total = SpaceNeed()
    for url in urls {
      let loc = try Self.location(url)
      let opened = try await open(loc.archiveFile)
      let members: [ArchiveEntry]
      if loc.isRoot {
        members = opened.index.entries
      } else if let entry = opened.index.entry(at: loc.innerPath) {
        members = entry.isDirectory ? opened.index.subtree(of: entry.path) : [entry]
      } else {
        continue
      }
      total += SpaceNeed(bytes: ArchiveEntry.totalFileSize(of: members), items: members.count)
    }
    return total
  }

  public func hasPassword(for archiveFile: URL) -> Bool {
    passwords.password(for: archiveFile) != nil
  }

  public func setPassword(_ password: String?, for archiveFile: URL) {
    passwords.set(password, for: archiveFile)
  }

  // MARK: Helpers

  static func location(_ url: URL) throws -> ArchiveURL.Location {
    guard let location = ArchiveURL.location(of: url) else {
      throw FileSystemError.noProvider(scheme: url.scheme ?? "file")
    }
    return location
  }

  /// Archive parsing is file I/O: never on the main actor. Cancelling the
  /// caller cancels the detached task too, so the readers' cancellation
  /// checks fire and a left extraction stops filling the disk.
  private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws
    -> T
  {
    let task = Task.detached(priority: .userInitiated) { try work() }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

/// Carries what `materialize` left out to its caller: written before the
/// call returns, read after it.
private final class LeftOutBox: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var value = LeftOutItems()
  var items: LeftOutItems {
    get {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      value = newValue
    }
  }
}
