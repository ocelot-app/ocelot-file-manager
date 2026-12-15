import Foundation

/// Conditional writes: a PUT or copy that must not replace an object that
/// appeared under its key, a DELETE that must not remove an object written
/// since it was listed. Storage that does not know a condition answers 501
/// (NotImplemented); from then on this client sends that request without
/// it, as before, rather than failing every upload.
extension S3Client {
  enum Precondition: Sendable {
    /// `If-None-Match: *`: only while nothing is at the key.
    case absent
    /// `If-Match`: only while the object still has this ETag.
    case unchanged(etag: String)

    var kind: S3Conditions.Kind {
      switch self {
      case .absent: return .absent
      case .unchanged: return .unchanged
      }
    }

    var header: (name: String, value: String) {
      switch self {
      case .absent: return ("if-none-match", "*")
      case .unchanged(let etag): return ("if-match", etag)
      }
    }
  }

  func send(
    _ method: String, bucket: String, key: String, query: [(String, String)] = [],
    headers: [String: String] = [:], body: Data? = nil, bodyFile: URL? = nil,
    precondition: Precondition?
  ) async throws -> Response {
    guard let precondition, conditions.allows(precondition.kind) else {
      return try await request(
        method, bucket: bucket, key: key, query: query, headers: headers, body: body,
        bodyFile: bodyFile)
    }
    var guarded = headers
    guarded[precondition.header.name] = precondition.header.value
    let response = try await request(
      method, bucket: bucket, key: key, query: query, headers: guarded, body: body,
      bodyFile: bodyFile)
    guard Self.isNotImplemented(response) else { return response }
    conditions.refuse(precondition.kind)
    return try await request(
      method, bucket: bucket, key: key, query: query, headers: headers, body: body,
      bodyFile: bodyFile)
  }

  static func isNotImplemented(_ response: Response) -> Bool {
    response.status == 501
      || (response.status >= 400 && S3XML.error(in: response.body)?.code == "NotImplemented")
  }

  /// A create-only write that found its key taken.
  func checkCreated(_ response: Response, name: String) throws {
    try checkWritten(response, name: name, precondition: .absent)
  }

  /// A 412 says the write's condition did not hold: the key was taken, or
  /// the object is no longer the version named.
  func checkWritten(_ response: Response, name: String, precondition: Precondition?) throws {
    if response.status == 412, let precondition {
      let last = S3Provider.lastComponent(of: name)
      switch precondition {
      case .absent: throw RemoteError.exists(last)
      case .unchanged: throw RemoteError.changedMeanwhile(last)
      }
    }
    try check(response, name: name)
  }
}

/// The conditions a server turned down, shared by every request of one client.
final class S3Conditions: @unchecked Sendable {
  enum Kind: Hashable, Sendable {
    case absent
    case unchanged
  }

  private let lock = NSLock()
  // Guarded by `lock`: only grows, once per kind a server refuses.
  private var refused: Set<Kind> = []

  func allows(_ kind: Kind) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return !refused.contains(kind)
  }

  func refuse(_ kind: Kind) {
    lock.lock()
    defer { lock.unlock() }
    refused.insert(kind)
  }
}
