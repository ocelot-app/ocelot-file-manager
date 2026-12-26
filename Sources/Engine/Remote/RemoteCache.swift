import Foundation

/// Where downloads land: `$TMPDIR/OcelotFM/Remote/<hash of the remote URL>/<name>`
/// (one folder per remote item, so names stay as they are and two servers'
/// files never collide). A download a paste copied into place is removed
/// (`discard`); what stays is purged at launch once older than a day.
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

  /// Marks a downloaded file read-only, so an app it is shown in does not
  /// save into a copy nobody uploads. Folders are left as they are.
  static func makeReadOnly(_ file: URL) {
    guard RemoteEditStore.stamp(of: file) != nil else { return }
    try? FileManager.default.setAttributes(
      [.posixPermissions: readOnlyPermissions], ofItemAtPath: file.path)
  }

  /// r--r--r--.
  private static let readOnlyPermissions = 0o444

  /// Removes downloads that were copied to where they were asked for, each
  /// with its folder. Only a folder this cache made, right inside `root`,
  /// is ever removed.
  func discard(_ downloads: [URL]) {
    for download in downloads {
      let folder = download.deletingLastPathComponent()
      guard FSIdentity.isSameFile(folder.deletingLastPathComponent(), root) else { continue }
      try? FileManager.default.removeItem(at: folder)
    }
  }

  func purge(olderThan age: TimeInterval = TemporaryFolders.maxAge, now: Date = Date()) {
    TemporaryFolders.purge(root, olderThan: age, now: now)
  }
}
