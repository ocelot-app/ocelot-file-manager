import Foundation

/// Where downloads land: `$TMPDIR/OcelotFM/Remote/<hash of the remote URL>/<name>`
/// (one folder per remote item, so names stay as they are and two servers'
/// files never collide). A download consumed by a paste is moved away; what
/// stays is purged at launch once older than a day, like archive extractions.
struct RemoteCache: Sendable {
  static let defaultRoot = TemporaryFolders.root.appendingPathComponent("Remote", isDirectory: true)

  let root: URL

  init(root: URL = RemoteCache.defaultRoot) { self.root = root }

  /// The local path for `remote`, its folder created; a stale copy is removed first.
  func prepareDownloadURL(for remote: URL) throws -> URL {
    let folder = root.appendingPathComponent(
      TemporaryFolders.hashName(remote.absoluteString), isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = remote.lastPathComponent.isEmpty ? "download" : remote.lastPathComponent
    return folder.appendingPathComponent(name)
  }

  func purge(olderThan age: TimeInterval = TemporaryFolders.maxAge, now: Date = Date()) {
    TemporaryFolders.purge(root, olderThan: age, now: now)
  }
}
