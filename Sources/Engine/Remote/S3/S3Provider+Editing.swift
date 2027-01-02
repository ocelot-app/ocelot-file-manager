import Foundation

/// Files opened in another app and written back (`RemoteEdits`).
extension S3Provider: RemoteEditingProvider {
  func version(of url: URL) async throws -> RemoteVersion {
    let location = try location(of: url)
    return try await location.client.version(bucket: try needBucket(location), key: location.key)
  }

  /// Storage that turns the condition down (501) is asked for the object's
  /// version right before the write (`S3Client.send`). A version that came
  /// without an ETag is written without a condition: the caller's own check
  /// of the version just before is then the only guard.
  @discardableResult
  func store(_ local: URL, at url: URL, when condition: RemoteWriteCondition) async throws
    -> String?
  {
    let location = try location(of: url)
    let bucket = try needBucket(location)
    switch condition {
    case .absent:
      return try await location.client.putFile(bucket: bucket, key: location.key, file: local)
    case .unchanged(let version):
      return try await location.client.putFile(
        bucket: bucket, key: location.key, file: local,
        precondition: version.etag.map { .unchanged(etag: $0) })
    }
  }
}
