import Foundation

/// Files opened in another app and written back (`RemoteEdits`).
extension WebDAVProvider: RemoteEditingProvider {
  /// One PROPFIND Depth 0. The version is read here and not from a GET's
  /// headers: a server that compresses an answer may give that answer an
  /// ETag of its own, which no later check would ever see again.
  func version(of url: URL) async throws -> RemoteVersion {
    let client = try clients.client(for: url)
    guard let entry = try await client.stat(try Self.httpURL(for: url)).entry,
      !entry.isCollection
    else { throw RemoteError.notFound(url.lastPathComponent) }
    return RemoteVersion(etag: entry.etag, size: entry.size, modified: entry.modified)
  }

  @discardableResult
  func store(_ local: URL, at url: URL, when condition: RemoteWriteCondition) async throws
    -> String?
  {
    let client = try clients.client(for: url)
    let target = try Self.httpURL(for: url)
    switch condition {
    case .absent: return try await client.upload(local, to: target)
    case .unchanged(let version):
      return try await client.replace(target, with: local, ifMatch: version.strongETag)
    }
  }
}
