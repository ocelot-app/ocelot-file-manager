import Foundation

/// One S3 endpoint over URLSession: ListBuckets, ListObjectsV2,
/// GET / PUT / DELETE / CopyObject, multipart upload. Every request is
/// signed with Signature V4; the service's own regional hosts are
/// virtual-hosted, every other endpoint path-style. Answers are size-capped.
final class S3Client: Sendable {
  static let maxResponseBytes = 32 * 1_024 * 1_024
  /// The most keys S3 returns in one listing page.
  static let keysPerPage = 1_000
  /// A folder with more keys than this is listed up to here; it also bounds
  /// how many pages a listing reads from a server that never ends it.
  static let maxListedKeys = 100_000
  /// Objects larger than this are uploaded in parts (S3 requires parts of 5 MB or more).
  static let multipartThreshold: Int64 = 64 * 1_024 * 1_024
  /// Small enough to retry cheaply, large enough to keep the request count down.
  static let partSize: Int64 = 16 * 1_024 * 1_024
  /// S3 accepts at most this many parts per upload.
  static let maxParts: Int64 = 10_000
  static let requestTimeout: TimeInterval = 30
  static let transferTimeout: TimeInterval = 6 * 60 * 60

  struct Object: Equatable, Sendable {
    let key: String
    let size: Int64
    let modified: Date?
    /// What the listing said the object's ETag is: a later write changes it.
    var etag: String? = nil
  }

  struct Listing: Equatable, Sendable {
    var folders: [String] = []  // common prefixes, each ending in "/"
    var objects: [Object] = []
  }

  let endpoint: URL
  let credentials: SigV4.Credentials
  /// The service's own hosts take the bucket as a subdomain; others as the first path segment.
  let virtualHosted: Bool
  private let session: URLSession
  /// Which conditional headers this server turned down (S3Client+Conditions).
  let conditions = S3Conditions()
  /// Tests pin the clock so signatures can be compared.
  let now: @Sendable () -> Date

  init(
    endpoint: URL, credentials: SigV4.Credentials, virtualHosted: Bool,
    configuration: URLSessionConfiguration = .ephemeral,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.endpoint = endpoint
    self.credentials = credentials
    self.virtualHosted = virtualHosted
    self.now = now
    configuration.timeoutIntervalForRequest = Self.requestTimeout
    configuration.timeoutIntervalForResource = Self.transferTimeout
    session = URLSession(configuration: configuration)
  }

  /// The service's own endpoint for a region.
  static func standardEndpoint(region: String) -> URL? {
    URL(string: "https://s3.\(region).amazonaws.com")
  }

  // MARK: Requests

  struct Response {
    let status: Int
    let headers: [String: String]
    let body: Data
  }

  /// The request URL and the signed path for `bucket` + `key`.
  func target(bucket: String?, key: String) -> (url: URL, path: String, host: String)? {
    guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
      let endpointHost = endpoint.host
    else { return nil }
    var path = ""
    if let bucket, !bucket.isEmpty {
      if virtualHosted {
        components.host = "\(bucket).\(endpointHost)"
      } else {
        path = "/" + bucket
      }
    }
    if !key.isEmpty { path += "/" + key }
    let encodedPath = path.isEmpty ? "/" : SigV4.encodedPath(path)
    components.percentEncodedPath = encodedPath
    guard let url = components.url, let host = components.host else { return nil }
    let hostHeader = components.port.map { "\(host):\($0)" } ?? host
    return (url, encodedPath, hostHeader)
  }

  func request(
    _ method: String, bucket: String?, key: String, query: [(String, String)] = [],
    headers extra: [String: String] = [:], body: Data? = nil, bodyFile: URL? = nil,
    signedPayload: Bool = true, maxBytes: Int = S3Client.maxResponseBytes
  ) async throws -> Response {
    let urlRequest = try signedRequest(
      method, bucket: bucket, key: key, query: query, headers: extra, body: body,
      bodyFile: bodyFile, signedPayload: signedPayload)
    let data: Data
    let response: URLResponse
    do {
      if let bodyFile {
        (data, response) = try await session.upload(
          for: urlRequest, fromFile: bodyFile, delegate: S3RedirectRefusal.shared)
      } else {
        let (bytes, streamed) = try await session.bytes(
          for: urlRequest, delegate: S3RedirectRefusal.shared)
        response = streamed
        data = try await BoundedBody.collect(bytes, of: streamed, upTo: maxBytes, describing: key)
      }
    } catch let error as URLError where error.code == .timedOut {
      throw FileSystemError.timedOut(path: key)
    }
    guard let http = response as? HTTPURLResponse else {
      throw RemoteError.malformedResponse("no HTTP status")
    }
    guard data.count <= maxBytes else { throw RemoteError.tooLarge("\(data.count) bytes") }
    return Response(status: http.statusCode, headers: http.lowercasedHeaders, body: data)
  }

  /// The request for `bucket` + `key`, signed; the payload hash covers `body`
  /// or `bodyFile` (or marks the payload unsigned).
  private func signedRequest(
    _ method: String, bucket: String?, key: String, query: [(String, String)] = [],
    headers extra: [String: String] = [:], body: Data? = nil, bodyFile: URL? = nil,
    signedPayload: Bool = true
  ) throws -> URLRequest {
    guard let target = target(bucket: bucket, key: key) else {
      throw RemoteError.malformedResponse("endpoint")
    }
    var components = URLComponents(url: target.url, resolvingAgainstBaseURL: false)
    if !query.isEmpty { components?.percentEncodedQuery = SigV4.canonicalQuery(query) }
    guard let url = components?.url else { throw RemoteError.malformedResponse("request URL") }
    let payloadHash: String
    if let bodyFile {
      payloadHash =
        signedPayload ? SigV4.hex(try SigV4.sha256(ofFile: bodyFile)) : SigV4.unsignedPayload
    } else {
      payloadHash = SigV4.hex(SigV4.sha256(body ?? Data()))
    }
    let date = now()
    var headers = extra
    headers["host"] = target.host
    headers["x-amz-content-sha256"] = payloadHash
    headers["x-amz-date"] = SigV4.amzDate(date)
    let signed = SigV4.Request(
      method: method, path: target.path, query: query, headers: headers, payloadHash: payloadHash,
      date: date)
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = method
    for (name, value) in headers where name != "host" {
      urlRequest.setValue(value, forHTTPHeaderField: name)
    }
    urlRequest.setValue(SigV4.sign(signed, with: credentials), forHTTPHeaderField: "Authorization")
    if let body { urlRequest.httpBody = body }
    return urlRequest
  }

  func check(_ response: Response, name: String, bucket: String? = nil) throws {
    guard !(200..<300).contains(response.status) else { return }
    let error = S3XML.error(in: response.body)
    switch (response.status, error?.code) {
    case (_, "RequestTimeTooSkewed"): throw RemoteError.clocksDiffer
    case (401, _), (_, "InvalidAccessKeyId"), (_, "SignatureDoesNotMatch"):
      throw RemoteError.authenticationFailed(endpoint.host ?? "S3")
    // A good key without the right for this bucket or action; a HEAD has
    // no body, so its 403 says no more than this.
    case (403, _): throw RemoteError.forbidden
    case (_, "NoSuchBucket"): throw RemoteError.notFound(bucket ?? name)
    case (404, _), (_, "NoSuchKey"): throw RemoteError.notFound(name)
    default:
      var message = error.map { "\($0.code): \($0.message)" } ?? ""
      if (300..<400).contains(response.status), let location = response.headers["location"] {
        message += (message.isEmpty ? "" : " ") + "Redirected to \(location)"
      }
      throw RemoteError.server(status: response.status, message: message)
    }
  }

  // MARK: Operations

  func listBuckets() async throws -> [String] {
    let response = try await request("GET", bucket: nil, key: "")
    try check(response, name: endpoint.host ?? "S3")
    return try S3XML.buckets(in: response.body)
  }

  /// One "folder" level: the common prefixes and the objects right under `prefix`, page by page.
  func list(bucket: String, prefix: String) async throws -> Listing {
    var listing = Listing()
    var query = [("list-type", "2"), ("delimiter", "/"), ("max-keys", String(Self.keysPerPage))]
    if !prefix.isEmpty { query.append(("prefix", prefix)) }
    // A listing may end at the cap: it shows what it can.
    _ = try await forEachPage(bucket: bucket, query: query, name: prefix) { page in
      listing.folders += page.folders
      listing.objects += page.objects.filter { $0.key != prefix }  // the folder marker itself
      return listing.folders.count + listing.objects.count
    }
    return listing
  }

  /// Every object under `prefix`, no delimiter (a folder's whole subtree),
  /// with the ETags listed. For changes: a list cut short at the cap would
  /// rename or delete part of a folder and call it done, so it is refused.
  func keys(bucket: String, under prefix: String) async throws -> [Object] {
    var objects: [Object] = []
    let query = [("list-type", "2"), ("max-keys", String(Self.keysPerPage)), ("prefix", prefix)]
    let end = try await forEachPage(bucket: bucket, query: query, name: prefix) { page in
      objects += page.objects
      return objects.count
    }
    // A service that ignores the prefix lists the whole bucket: acting on
    // that list would rename or delete everything in it.
    guard objects.allSatisfy({ S3Provider.suffix(of: $0.key, under: prefix) != nil }) else {
      throw RemoteError.malformedResponse("the listing of \(prefix) holds keys outside it")
    }
    switch end {
    case .last: return objects
    case .capped: throw RemoteError.tooManyObjects(S3Provider.lastComponent(of: prefix))
    case .stuck: throw RemoteError.malformedResponse("the listing of \(prefix) does not advance")
    }
  }

  /// How a listing ended: on the server's last page, at the key cap (or
  /// the pages it allows), or on a continuation token that repeats.
  enum ListingEnd {
    case last
    case capped
    case stuck
  }

  /// Walks a ListObjectsV2 query's pages; `consume` returns how many keys are
  /// collected so far.
  private func forEachPage(
    bucket: String, query: [(String, String)], name: String,
    consume: (S3XML.Page) -> Int
  ) async throws -> ListingEnd {
    var token: String?
    var pages = 0
    let maxPages = Self.maxListedKeys / Self.keysPerPage
    repeat {
      var query = query
      if let token { query.append(("continuation-token", token)) }
      let response = try await request("GET", bucket: bucket, key: "", query: query)
      // The top of a bucket has no name of its own.
      try check(response, name: name.isEmpty ? bucket : name, bucket: bucket)
      let page = try S3XML.listing(in: response.body)
      let collected = consume(page)
      pages += 1
      try Task.checkCancellation()
      guard let next = page.nextToken else {
        // The older form of the listing marks a page as cut and gives no
        // token to go on with: what was read is a part of the folder, and
        // a rename, a delete or a download would take it for the whole.
        guard !page.isTruncated else {
          throw RemoteError.malformedResponse("the listing of \(name) is cut short")
        }
        return .last
      }
      guard next != token else { return .stuck }
      guard collected < Self.maxListedKeys, pages < maxPages else { return .capped }
      token = next
    } while true
  }

  /// Creates the object; one that appeared under the key since the
  /// listing is never replaced (`RemoteError.exists`).
  func put(bucket: String, key: String, data: Data) async throws {
    let response = try await send(
      "PUT", bucket: bucket, key: key, body: data, precondition: .absent)
    try checkCreated(response, name: key)
  }

  /// Creates the object by default; with `.unchanged` it replaces the
  /// object only while it still has that ETag (`RemoteError.changedMeanwhile`),
  /// and with nil whatever is there. Returns the ETag the answer names; an
  /// upload in parts names none here.
  @discardableResult
  func putFile(
    bucket: String, key: String, file: URL, precondition: Precondition? = .absent
  ) async throws -> String? {
    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    if size > Self.multipartThreshold {
      try await multipartUpload(
        bucket: bucket, key: key, file: file, size: size, precondition: precondition)
      return nil
    }
    let response = try await send(
      "PUT", bucket: bucket, key: key, bodyFile: file, precondition: precondition)
    try checkWritten(response, name: key, precondition: precondition)
    return response.headers["etag"]
  }

  /// Straight to a file: an object may be larger than memory. True when the
  /// answer named the object's length and all of it came.
  func download(bucket: String, key: String, to local: URL) async throws -> Bool {
    let urlRequest = try signedRequest("GET", bucket: bucket, key: key)
    let (temp, response): (URL, URLResponse)
    do {
      (temp, response) = try await session.download(
        for: urlRequest, delegate: S3RedirectRefusal.shared)
    } catch let error as URLError where error.code == .timedOut {
      throw FileSystemError.timedOut(path: key)
    }
    guard let http = response as? HTTPURLResponse else {
      throw RemoteError.malformedResponse("no HTTP status")
    }
    // Only 200 carries the whole object.
    guard http.statusCode == 200 else {
      // The error body (if any) is short XML; read only as much as a reason needs.
      let body = (try? FileHandle(forReadingFrom: temp))?.readData(ofLength: Self.maxErrorBodyBytes)
      try? FileManager.default.removeItem(at: temp)
      try check(
        Response(status: http.statusCode, headers: http.lowercasedHeaders, body: body ?? Data()),
        name: key)
      throw RemoteError.server(status: http.statusCode, message: "no file body")
    }
    let isWhole = try RemoteTransfers.isWhole(temp, of: http, name: key)
    try? FileManager.default.removeItem(at: local)
    try FileManager.default.moveItem(at: temp, to: local)
    return isWhole
  }

  static let maxErrorBodyBytes = 4_096

  /// With `etag`, only while the object still has it: false when it was
  /// written since, and it is left alone.
  @discardableResult
  func delete(bucket: String, key: String, etag: String? = nil) async throws -> Bool {
    let response = try await send(
      "DELETE", bucket: bucket, key: key, precondition: etag.map { .unchanged(etag: $0) })
    if response.status == 412 { return false }
    try check(response, name: key)
    return true
  }

  /// A copy and the end of a multipart upload can fail after the status
  /// line was sent: the answer is then 200 with an Error document as its
  /// body, and nothing was written.
  func checkBodyIsNoError(_ response: Response) throws {
    guard let error = S3XML.error(in: response.body) else { return }
    throw RemoteError.server(status: response.status, message: "\(error.code): \(error.message)")
  }

  /// Copies onto a free key only, and with `sourceETag` only the version
  /// listed: either failing is `RemoteError.changedMeanwhile`.
  func copy(bucket: String, from source: String, to key: String, sourceETag: String? = nil)
    async throws
  {
    var headers = ["x-amz-copy-source": SigV4.encode("/" + bucket + "/" + source, keepSlash: true)]
    if let sourceETag { headers["x-amz-copy-source-if-match"] = sourceETag }
    let response = try await send(
      "PUT", bucket: bucket, key: key, headers: headers, precondition: .absent)
    if response.status == 412 { throw await refusedCopy(bucket: bucket, from: source, to: key) }
    try check(response, name: key)
    try checkBodyIsNoError(response)
  }

  /// Either condition refuses with the same 412: a key at the target that
  /// appeared meanwhile, or a source written anew. The target decides which.
  private func refusedCopy(bucket: String, from source: String, to key: String) async -> Error {
    let target = try? await request("HEAD", bucket: bucket, key: key)
    switch target?.status {
    case 200: return RemoteError.exists(S3Provider.lastComponent(of: key))
    case 404: return RemoteError.changedMeanwhile(source)
    default: return RemoteError.server(status: 412, message: "")
    }
  }

  /// The object's ETag, nil when the server sends none.
  func etag(bucket: String, key: String) async throws -> String? {
    let response = try await request("HEAD", bucket: bucket, key: key)
    try check(response, name: key)
    return response.headers["etag"]
  }

  /// The object's ETag and size as a HEAD gives them.
  func version(bucket: String, key: String) async throws -> RemoteVersion {
    let response = try await request("HEAD", bucket: bucket, key: key)
    try check(response, name: key)
    return RemoteVersion(
      etag: response.headers["etag"],
      size: response.headers["content-length"].flatMap { Int64($0) }, modified: nil)
  }

  /// `partSize`, or larger for a file that would need more than `maxParts`
  /// parts of it (over 160 GB): the upload would fail at part 10 001.
  static func partSize(for size: Int64) -> Int64 {
    max(partSize, (size + maxParts - 1) / maxParts)
  }

  /// CreateMultipartUpload → UploadPart… → CompleteMultipartUpload; an
  /// interrupted upload is aborted so the parts do not linger (and cost).
  private func multipartUpload(
    bucket: String, key: String, file: URL, size: Int64, precondition: Precondition?
  ) async throws {
    let start = try await request("POST", bucket: bucket, key: key, query: [("uploads", "")])
    try check(start, name: key)
    let uploadID = try S3XML.uploadID(in: start.body)
    var etags: [String] = []
    do {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      var number = 1
      let partBytes = Int(Self.partSize(for: size))
      while let part = try handle.read(upToCount: partBytes), !part.isEmpty {
        try Task.checkCancellation()
        let response = try await request(
          "PUT", bucket: bucket, key: key,
          query: [("partNumber", String(number)), ("uploadId", uploadID)], body: part)
        try check(response, name: key)
        guard let etag = response.headers["etag"] else {
          throw RemoteError.malformedResponse("no ETag for part \(number)")
        }
        etags.append(etag)
        number += 1
      }
      let completion = S3XML.completeMultipart(etags: etags)
      let done = try await send(
        "POST", bucket: bucket, key: key, query: [("uploadId", uploadID)], body: completion,
        precondition: precondition)
      try checkWritten(done, name: key, precondition: precondition)
      try checkBodyIsNoError(done)
    } catch {
      // Cancellation is how uploads usually stop: a request from this task
      // would fail at once and leave the parts (billed) on the server, so the
      // abort runs on a task of its own.
      await Task.detached(priority: .utility) { [self] in
        _ = try? await request("DELETE", bucket: bucket, key: key, query: [("uploadId", uploadID)])
      }.value
      throw error
    }
  }
}
