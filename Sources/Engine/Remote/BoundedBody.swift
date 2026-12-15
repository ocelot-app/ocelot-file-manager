import Foundation

/// Reads a response body as it streams in and stops at a cap: a server that
/// keeps sending (hostile, or broken) must not fill memory before the size is
/// even known, which a buffered `data(for:)` cannot prevent.
enum BoundedBody {
  static func collect(
    _ bytes: URLSession.AsyncBytes, of response: URLResponse, upTo maxBytes: Int,
    describing what: String
  ) async throws -> Data {
    let announced = response.expectedContentLength
    if announced > Int64(maxBytes) { throw RemoteError.tooLarge("\(announced) bytes, \(what)") }
    var data = Data()
    if announced > 0 { data.reserveCapacity(Int(announced)) }
    for try await byte in bytes {
      data.append(byte)
      if data.count > maxBytes { throw RemoteError.tooLarge("over \(maxBytes) bytes, \(what)") }
    }
    return data
  }
}
