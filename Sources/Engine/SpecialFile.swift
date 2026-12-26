import Foundation

/// A named pipe, a socket or a device node: an entry with no bytes of its
/// own. A pipe opened for reading waits for a writer that may never come, a
/// socket cannot be opened at all, and a device may never end. So nothing
/// reads one as if it were a file: a copy leaves it out and says so, and
/// what cannot leave it out (Compress, an upload of the item itself) refuses.
public enum SpecialFile {
  /// The item was left where it is; `errorDescription` is the report line.
  public struct NotCopied: LocalizedError, Equatable {
    public let name: String

    public var errorDescription: String? {
      String(
        localized:
          "“\(NameDirection.isolated(name))” is a pipe, a socket or a device and was not copied.")
    }
  }

  /// The entry itself, never what a link leads to.
  public static func isSpecial(_ url: URL) -> Bool {
    var status = stat()
    let found = url.withUnsafeFileSystemRepresentation { path in
      path.map { lstat($0, &status) == 0 } ?? false
    }
    return found && isSpecial(mode: status.st_mode)
  }

  static func isSpecial(mode: mode_t) -> Bool {
    switch mode & S_IFMT {
    case S_IFIFO, S_IFSOCK, S_IFCHR, S_IFBLK: return true
    default: return false
    }
  }

  /// The first special entry among `urls` and all they hold, links not
  /// followed; nil when there is none. One walk that reads no file.
  static func first(in urls: [URL]) throws -> URL? {
    for url in urls {
      if isSpecial(url) { return url }
      guard
        let walk = FileManager.default.enumerator(
          at: url, includingPropertiesForKeys: [.fileResourceTypeKey], options: [])
      else { continue }
      for case let entry as URL in walk {
        try Task.checkCancellation()
        let type = (try? entry.resourceValues(forKeys: [.fileResourceTypeKey]))?.fileResourceType
        if let type, specialTypes.contains(type) { return entry }
      }
    }
    return nil
  }

  private static let specialTypes: Set<URLFileResourceType> = [
    .namedPipe, .socket, .characterSpecial, .blockSpecial,
  ]

  /// Opens a file to read its bytes, a link followed. Opened without
  /// waiting and checked afterwards, so a pipe that took the file's place
  /// since it was listed is refused, never waited on.
  static func openRegularFile(_ url: URL) throws -> FileHandle {
    let fd = url.withUnsafeFileSystemRepresentation { path in
      path.map { open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } ?? -1
    }
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var status = stat()
    guard fstat(fd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
      throw POSIXError(.EFTYPE)
    }
    return handle
  }
}
