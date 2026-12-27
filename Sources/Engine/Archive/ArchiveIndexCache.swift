import Foundation

/// Opened archives, keyed by path + modification date + size so a rewritten
/// file is re-read. Lock-based (not an actor) on purpose: the synchronous
/// search walk opens archives from a plain thread.
public final class ArchiveIndexCache: @unchecked Sendable {
  // @unchecked: `opened` and `order` are touched only under `lock`; readers are value types.
  public static let shared = ArchiveIndexCache()
  public static let defaultCapacity = 8

  public struct Opened: Sendable {
    public let archiveFile: URL
    public let format: ArchiveFormat
    public let index: ArchiveIndex
    public let key: String
    let reader: any ArchiveReader

    /// Throws when the file is no longer the one that was opened. A reader
    /// goes by the offsets of its listing: in an archive written anew they
    /// lead to other entries' bytes, which a tar has no checksum to tell.
    func checkIsSameFile() throws {
      guard (try? ArchiveIndexCache.key(for: FSAccess.uncached(archiveFile))) == key else {
        throw ArchiveUpdateError.archiveChangedMeanwhile
      }
    }
  }

  private let lock = NSLock()
  private var opened: [String: Opened] = [:]
  private var order: [String] = []
  private let capacity: Int

  public init(capacity: Int = ArchiveIndexCache.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  /// Reads the archive's table of contents (cached). Blocking: callers run it
  /// off the main actor (the pane does, through its provider).
  public func open(_ archiveFile: URL) throws -> Opened {
    let file = archiveFile.standardizedFileURL
    let key = try Self.key(for: file)
    lock.lock()
    if let hit = opened[key] {
      order.removeAll { $0 == key }
      order.append(key)
      lock.unlock()
      return hit
    }
    lock.unlock()
    // Read outside the lock: one slow archive must not block the others.
    let (format, reader) = try ArchiveReaders.open(file)
    let index = ArchiveIndex(rawEntries: try reader.readEntries())
    let entry = Opened(archiveFile: file, format: format, index: index, key: key, reader: reader)
    lock.lock()
    opened[key] = entry
    order.removeAll { $0 == key }
    order.append(key)
    while order.count > capacity, let oldest = order.first {
      order.removeFirst()
      opened[oldest] = nil
    }
    lock.unlock()
    return entry
  }

  public func forget(_ archiveFile: URL) {
    lock.lock()
    let path = archiveFile.standardizedFileURL.path + "|"
    for key in opened.keys where key.hasPrefix(path) { opened[key] = nil }
    order.removeAll { $0.hasPrefix(path) }
    lock.unlock()
  }

  /// `path|mtime|size` — the same identity the thumbnail cache uses.
  public static func key(for archiveFile: URL) throws -> String {
    let values = try archiveFile.resourceValues(forKeys: [
      .contentModificationDateKey, .fileSizeKey, .isDirectoryKey,
    ])
    guard values.isDirectory != true else {
      throw ArchiveReadError.corrupt("a folder is not an archive")
    }
    // A pipe named like an archive would be opened to read its first bytes,
    // and that waits for a writer. `stat` follows a link to the archive.
    var status = stat()
    guard stat(archiveFile.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
      throw ArchiveReadError.corrupt("not a file")
    }
    return
      "\(archiveFile.path)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)"
  }
}

/// Passwords the user typed for protected zips, kept in memory for the session only.
public final class ArchivePasswords: @unchecked Sendable {
  public static let shared = ArchivePasswords()
  private let lock = NSLock()
  private var byPath: [String: String] = [:]

  public init() {}

  public func password(for archiveFile: URL) -> String? {
    lock.lock()
    defer { lock.unlock() }
    return byPath[archiveFile.standardizedFileURL.path]
  }

  public func set(_ password: String?, for archiveFile: URL) {
    lock.lock()
    byPath[archiveFile.standardizedFileURL.path] = password
    lock.unlock()
  }
}
