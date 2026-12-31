import Foundation
import XCTest

/// Answers every request of a stubbed URLSession from a handler, and records
/// what was asked. One handler per process (URLProtocol is registered by
/// class): a test process runs one test at a time, whichever classes it was given.
final class StubURLProtocol: URLProtocol {
  struct Recorded: Equatable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?
  }

  struct Reply {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
    /// Servers name the length of a body; false for one that does not.
    var namesLength = true
    init(_ status: Int, headers: [String: String] = [:], body: Data = Data()) {
      self.status = status
      self.headers = headers
      self.body = body
    }
    init(_ status: Int, xml: String) {
      self.init(status, headers: ["Content-Type": "application/xml"], body: Data(xml.utf8))
    }
  }

  typealias Handler = @Sendable (Recorded) -> Reply

  private static let lock = NSLock()
  // Guarded by `lock`.
  nonisolated(unsafe) private static var handler: Handler = { _ in Reply(500) }
  nonisolated(unsafe) private static var recorded: [Recorded] = []

  static func install(_ handler: @escaping Handler) {
    lock.lock()
    defer { lock.unlock() }
    Self.handler = handler
    recorded = []
  }

  static var requests: [Recorded] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  static func configuration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return configuration
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    var headers: [String: String] = [:]
    for (name, value) in request.allHTTPHeaderFields ?? [:] { headers[name.lowercased()] = value }
    let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
    let recorded = Recorded(
      method: request.httpMethod ?? "GET", url: url, headers: headers, body: body)
    Self.lock.lock()
    Self.recorded.append(recorded)
    let handler = Self.handler
    Self.lock.unlock()
    let reply = handler(recorded)
    var fields = reply.headers
    if reply.namesLength, recorded.method == "GET", fields["Content-Length"] == nil {
      fields["Content-Length"] = String(reply.body.count)
    }
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: fields)
    else { return }
    // A 3xx with a Location is a redirect: the session asks its delegate
    // whether to follow, exactly as it does for a real server.
    if Self.redirectStatuses.contains(reply.status),
      let location = reply.headers["Location"].flatMap({ URL(string: $0, relativeTo: url) })
    {
      var next = request
      next.url = location
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: reply.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

  override func stopLoading() {}

  private static func read(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      guard count > 0 else { break }
      data.append(buffer, count: count)
    }
    return data
  }
}

extension StubURLProtocol.Recorded {
  /// The decoded path with its trailing slash (`URL.path` drops it).
  var path: String { URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.path }
  var query: String { url.query ?? "" }
}
