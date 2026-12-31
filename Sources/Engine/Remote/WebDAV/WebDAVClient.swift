import Foundation

/// One WebDAV server over URLSession: PROPFIND, GET, PUT, MKCOL,
/// MOVE, COPY, DELETE. Basic and Digest through the session's challenge
/// delegate; a wrong password fails the call instead of asking again
/// (the UI tells the user to change it). The password goes only to the host
/// the request was made to, redirects never leave it, and every answer is
/// size-capped as it arrives.
final class WebDAVClient: NSObject, Sendable, URLSessionTaskDelegate {
  /// A multistatus bigger than this is not a folder listing anyone can use.
  static let maxResponseBytes = 32 * 1_024 * 1_024
  /// Listing a folder with more entries than this stops there.
  static let maxEntries = 100_000
  static let requestTimeout: TimeInterval = 30
  /// Transfers of big files may legitimately take long; the request budget
  /// above still catches a server that stops talking.
  static let transferTimeout: TimeInterval = 6 * 60 * 60

  struct Entry: Equatable, Sendable {
    let href: String
    let name: String
    let isCollection: Bool
    let size: Int64?
    let modified: Date?
    let contentType: String?
    /// Changes whenever the entry changes; on a collection, some servers
    /// change it when anything inside does.
    var etag: String? = nil
    /// `getlastmodified` as the server wrote it (a stamp when there is no ETag).
    var modifiedText: String? = nil
  }

  struct Quota: Equatable, Sendable {
    let available: Int64?
    let used: Int64?
  }

  let host: String
  let user: String
  let password: String
  private let session: URLSession

  init(
    host: String, user: String, password: String,
    configuration: URLSessionConfiguration = .ephemeral
  ) {
    self.host = host
    self.user = user
    self.password = password
    configuration.timeoutIntervalForRequest = Self.requestTimeout
    configuration.timeoutIntervalForResource = Self.transferTimeout
    configuration.httpAdditionalHeaders = ["User-Agent": "\(AppIdentity.fullName) WebDAV"]
    // Challenges reach the task delegate (self, per call), not a session delegate.
    session = URLSession(configuration: configuration)
    super.init()
  }

  // MARK: Challenges

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
  ) async
    -> (URLSession.AuthChallengeDisposition, URLCredential?)
  {
    let method = challenge.protectionSpace.authenticationMethod
    guard
      method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest
    else {
      return (.performDefaultHandling, nil)
    }
    // The second ask means the first answer was refused: stop, do not loop.
    guard challenge.previousFailureCount == 0, !user.isEmpty else {
      return (.cancelAuthenticationChallenge, nil)
    }
    guard let requested = task.originalRequest?.url,
      Self.challenge(challenge.protectionSpace, isFrom: requested)
    else {
      return (.cancelAuthenticationChallenge, nil)
    }
    return (.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
  }

  /// Only the server that was asked gets the password: the challenge must
  /// name the request's host, port and scheme. Plain http reaches here only
  /// for a server the user marked as allowed insecure.
  static func challenge(_ space: URLProtectionSpace, isFrom url: URL) -> Bool {
    guard let host = url.host, let scheme = url.scheme?.lowercased() else { return false }
    return space.host.lowercased() == host.lowercased()
      && space.port == (url.port ?? Self.defaultPort(of: scheme))
      && space.protocol?.lowercased() == scheme
  }

  /// A redirect is followed only on the same server, and never from https
  /// down to http: elsewhere the next request would carry the password to
  /// another party, or in clear text.
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    guard let from = task.originalRequest?.url, let to = request.url,
      Self.redirectStaysOnServer(from: from, to: to)
    else { return nil }
    return request
  }

  static func redirectStaysOnServer(from: URL, to: URL) -> Bool {
    guard let fromHost = from.host, let toHost = to.host,
      let fromScheme = from.scheme?.lowercased(), let toScheme = to.scheme?.lowercased(),
      fromHost.lowercased() == toHost.lowercased()
    else { return false }
    if fromScheme == toScheme {
      return (from.port ?? Self.defaultPort(of: fromScheme))
        == (to.port ?? Self.defaultPort(of: toScheme))
    }
    return toScheme == "https"  // an upgrade is welcome, a downgrade is not
  }

  private static func defaultPort(of scheme: String) -> Int { scheme == "https" ? 443 : 80 }

  // MARK: Requests

  struct Response {
    let status: Int
    let headers: [String: String]
    let body: Data
  }

  private func request(
    _ method: String, _ url: URL, headers: [String: String] = [:], body: Data? = nil,
    bodyFile: URL? = nil, maxBytes: Int = WebDAVClient.maxResponseBytes
  ) async throws -> Response {
    var request = URLRequest(url: url)
    request.httpMethod = method
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    if let body { request.httpBody = body }
    let data: Data
    let response: URLResponse
    do {
      if let bodyFile {
        (data, response) = try await session.upload(
          for: request, fromFile: bodyFile, delegate: self)
      } else {
        let (bytes, streamed) = try await session.bytes(for: request, delegate: self)
        response = streamed
        data = try await BoundedBody.collect(
          bytes, of: streamed, upTo: maxBytes, describing: url.path)
      }
    } catch let error as URLError where error.code == .userCancelledAuthentication {
      throw signInError(asked: url, failing: error.failingURL)
    } catch let error as URLError where error.code == .timedOut {
      throw FileSystemError.timedOut(path: url.path)
    }
    guard let http = response as? HTTPURLResponse else {
      throw RemoteError.malformedResponse("no HTTP status")
    }
    guard data.count <= maxBytes else { throw RemoteError.tooLarge("\(data.count) bytes") }
    if http.statusCode == 407 { throw RemoteError.proxySignIn }
    if http.statusCode == 401 { throw signInError(asked: url, failing: http.url) }
    return Response(status: http.statusCode, headers: http.lowercasedHeaders, body: data)
  }

  /// Why no sign-in took place. The password goes only to the address the
  /// user saved, so after a redirect to another one nothing was sent.
  private func signInError(asked: URL, failing: URL?) -> RemoteError {
    if let failing, failing.scheme?.lowercased() != asked.scheme?.lowercased() {
      return .server(status: 401, message: "Redirected to \(failing.absoluteString)")
    }
    return user.isEmpty ? .signInMissing(host) : .authenticationFailed(host)
  }

  private func check(_ response: Response, _ url: URL, allowing: Set<Int> = []) throws {
    switch response.status {
    case 200..<300: return
    case _ where allowing.contains(response.status): return
    case 404: throw RemoteError.notFound(url.lastPathComponent)
    case 412: throw RemoteError.exists(url.lastPathComponent)
    default:
      throw RemoteError.server(status: response.status, message: Self.message(in: response.body))
    }
  }

  /// For DELETE, MOVE and COPY: on a folder the server answers 207 when it
  /// could not change a member, so the request did only a part of its work.
  /// `source` is what a MOVE or COPY takes: a 404 is about that item, while
  /// a clash is about the name it goes to.
  private func checkWhole(_ response: Response, _ url: URL, source: URL? = nil) throws {
    if response.status == 404, let source {
      throw RemoteError.notFound(source.lastPathComponent)
    }
    try check(response, url)
    guard response.status == 207,
      let failure = try WebDAVMultistatus.firstFailure(in: response.body)
    else { return }
    throw RemoteError.server(status: failure.status, message: "\(failure.name): not changed")
  }

  /// A short reason from an error body, when the server sent text.
  static func message(in body: Data) -> String {
    guard !body.isEmpty, body.count <= 4_096, let text = String(data: body, encoding: .utf8) else {
      return ""
    }
    let stripped = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)
      .description
  }

  // MARK: Operations

  private static let propfindBody = Data(
    """
    <?xml version="1.0" encoding="utf-8"?>
    <D:propfind xmlns:D="DAV:"><D:prop>
    <D:resourcetype/><D:getcontentlength/><D:getlastmodified/><D:getcontenttype/><D:getetag/>
    <D:quota-available-bytes/><D:quota-used-bytes/>
    </D:prop></D:propfind>
    """.utf8)

  /// The folder's entries (Depth 1), the folder itself excluded.
  func list(_ folder: URL) async throws -> [Entry] {
    let response = try await request(
      "PROPFIND", folder,
      headers: ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"],
      body: Self.propfindBody)
    try check(response, folder)
    guard response.status == 207 else {
      throw RemoteError.malformedResponse("expected 207 Multi-Status, got \(response.status)")
    }
    let entries = try WebDAVMultistatus.parse(response.body, maxEntries: Self.maxEntries)
    // An href may be an absolute URI (RFC 4918): compare paths, or the folder
    // would list itself and navigation would recurse into it.
    let own = Self.normalizedPath(folder.path)
    return entries.filter { Self.normalizedPath(URL(string: $0.href)?.path ?? $0.href) != own }
  }

  /// Depth 0: the folder exists, and its quota when the server tells it.
  func stat(_ url: URL) async throws -> (entry: Entry?, quota: Quota) {
    let response = try await request(
      "PROPFIND", url, headers: ["Depth": "0", "Content-Type": "application/xml; charset=utf-8"],
      body: Self.propfindBody)
    try check(response, url)
    let parsed = try WebDAVMultistatus.parseWithQuota(response.body, maxEntries: 2)
    return (parsed.entries.first, parsed.quota)
  }

  func exists(_ url: URL) async throws -> Bool {
    do {
      _ = try await stat(url)
      return true
    } catch RemoteError.notFound {
      return false
    }
  }

  /// True when the answer named the file's length and all of it came.
  func download(_ url: URL, to local: URL) async throws -> Bool {
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    let (temp, response): (URL, URLResponse)
    do {
      (temp, response) = try await session.download(for: request, delegate: self)
    } catch let error as URLError where error.code == .userCancelledAuthentication {
      throw RemoteError.authenticationFailed(host)
    } catch let error as URLError where error.code == .timedOut {
      throw FileSystemError.timedOut(path: url.path)
    }
    guard let http = response as? HTTPURLResponse else {
      throw RemoteError.malformedResponse("no HTTP status")
    }
    guard http.statusCode != 401 else { throw RemoteError.authenticationFailed(host) }
    guard http.statusCode == 200 else {
      // Only 200 carries the file: a 204 or 206 would leave `local` missing.
      try? FileManager.default.removeItem(at: temp)
      try check(Response(status: http.statusCode, headers: [:], body: Data()), url)
      throw RemoteError.server(status: http.statusCode, message: "no file body")
    }
    let isWhole = try RemoteTransfers.isWhole(temp, of: http, name: url.lastPathComponent)
    try? FileManager.default.removeItem(at: local)
    try FileManager.default.moveItem(at: temp, to: local)
    return isWhole
  }

  /// PUT creates only (`If-None-Match: *`): a file that appeared under the
  /// name since the listing, or under the same name in another case on a
  /// server that ignores case, answers 412 and is reported, never replaced.
  private static let createOnly = [
    "Content-Type": "application/octet-stream", "If-None-Match": "*",
  ]

  @discardableResult
  func upload(_ local: URL, to url: URL) async throws -> String? {
    let response = try await request("PUT", url, headers: Self.createOnly, bodyFile: local)
    try check(response, url)
    return response.headers["etag"]
  }

  func put(_ data: Data, to url: URL) async throws {
    let response = try await request("PUT", url, headers: Self.createOnly, body: data)
    try check(response, url)
  }

  /// PUT over the file at `url`: with `etag`, only while the file still has
  /// it (`If-Match`), so a file someone wrote meanwhile answers 412 and stays.
  /// Returns the new file's ETag, when the answer names it.
  func replace(_ url: URL, with local: URL, ifMatch etag: String?) async throws -> String? {
    var headers = ["Content-Type": "application/octet-stream"]
    if let etag { headers["If-Match"] = etag }
    let response = try await request("PUT", url, headers: headers, bodyFile: local)
    if response.status == 412 { throw RemoteError.changedMeanwhile(url.lastPathComponent) }
    try check(response, url)
    return response.headers["etag"]
  }

  func makeCollection(_ url: URL) async throws {
    let response = try await request("MKCOL", url)
    if response.status == 405 { throw RemoteError.exists(url.lastPathComponent) }
    try check(response, url)
  }

  /// MOVE / COPY with `Overwrite: F`: a clash is reported, never silently replaced.
  func move(_ url: URL, to destination: URL) async throws {
    let response = try await request(
      "MOVE", url, headers: ["Destination": destination.absoluteString, "Overwrite": "F"])
    try checkWhole(response, destination, source: url)
  }

  func copy(_ url: URL, to destination: URL) async throws {
    let response = try await request(
      "COPY", url, headers: ["Destination": destination.absoluteString, "Overwrite": "F"])
    try checkWhole(response, destination, source: url)
  }

  func delete(_ url: URL) async throws {
    let response = try await request("DELETE", url)
    try checkWhole(response, url)
  }

  /// For comparing paths only: "/a/b/" and "/a/b" are one path, and
  /// percent-encoding is removed. (Swift's `==` already treats composed and
  /// decomposed spellings as one string, so no Unicode normalization is needed.)
  static func normalizedPath(_ path: String) -> String {
    var decoded = path.removingPercentEncoding ?? path
    if decoded.count > 1, decoded.hasSuffix("/") { decoded.removeLast() }
    return decoded.isEmpty ? "/" : decoded
  }
}
