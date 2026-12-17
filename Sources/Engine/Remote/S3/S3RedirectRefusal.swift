import Foundation

/// S3 requests are never redirected. The signature covers the host, so a
/// redirect elsewhere could only fail there, while following it would send
/// the request, an upload's body included, wherever the server points, or
/// down to plain http. The 3xx comes back as the answer and fails the call.
final class S3RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
  static let shared = S3RedirectRefusal()

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    nil
  }
}
