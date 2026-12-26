import CommonCrypto
import Foundation

/// Signature Version 4 for S3, on CommonCrypto. Pure: the
/// request's parts in, the `Authorization` header out — so the published
/// test vectors can check it.
enum SigV4 {
  static let algorithm = "AWS4-HMAC-SHA256"
  static let service = "s3"
  /// S3 accepts an unsigned body over HTTPS; a file is then streamed, not hashed twice.
  static let unsignedPayload = "UNSIGNED-PAYLOAD"
  static let emptyPayloadHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  struct Credentials: Sendable, Equatable {
    let accessKey: String
    let secretKey: String
    let region: String
  }

  /// The parts of one request that are signed.
  struct Request: Sendable {
    var method: String
    var path: String  // percent-encoded, starting with "/"
    var query: [(String, String)]  // raw names and values
    var headers: [String: String]  // the ones to sign, `host` included
    var payloadHash: String
    var date: Date
  }

  static func sign(_ request: Request, with credentials: Credentials) -> String {
    let amzDate = amzDate(request.date)
    let dayStamp = String(amzDate.prefix(8))
    let scope = "\(dayStamp)/\(credentials.region)/\(service)/aws4_request"
    let (canonicalHeaders, signedHeaders) = canonicalHeaders(request.headers)
    let canonicalRequest = [
      request.method, request.path, canonicalQuery(request.query), canonicalHeaders, signedHeaders,
      request.payloadHash,
    ]
    .joined(separator: "\n")
    let stringToSign = [algorithm, amzDate, scope, hex(sha256(Data(canonicalRequest.utf8)))].joined(
      separator: "\n")
    let signature = hex(hmac(signingKey(credentials, day: dayStamp), Data(stringToSign.utf8)))
    return
      "\(algorithm) Credential=\(credentials.accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
  }

  // MARK: Pieces

  static func amzDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    return formatter.string(from: date)
  }

  static func canonicalHeaders(_ headers: [String: String]) -> (canonical: String, signed: String) {
    let normalized = headers.map {
      (name: $0.key.lowercased(), value: $0.value.trimmingCharacters(in: .whitespaces))
    }
    .sorted { $0.name < $1.name }
    let canonical = normalized.map { "\($0.name):\($0.value)\n" }.joined()
    let signed = normalized.map(\.name).joined(separator: ";")
    return (canonical, signed)
  }

  private struct QueryItem {
    let name: String
    let value: String
  }

  /// Names and values encoded, sorted by name then value, joined like a query string.
  static func canonicalQuery(_ query: [(String, String)]) -> String {
    let items = query.map { pair in QueryItem(name: encode(pair.0), value: encode(pair.1)) }
    let sorted = items.sorted { left, right in
      left.name == right.name ? left.value < right.value : left.name < right.name
    }
    return sorted.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
  }

  /// RFC 3986 unreserved characters stay; everything else is %XX, uppercase.
  static func encode(_ text: String, keepSlash: Bool = false) -> String {
    var allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
    if keepSlash { allowed.insert("/") }
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
  }

  /// A key as the request path: each segment encoded, slashes kept.
  static func encodedPath(_ path: String) -> String {
    let encoded = encode(path, keepSlash: true)
    return encoded.hasPrefix("/") ? encoded : "/" + encoded
  }

  static func signingKey(_ credentials: Credentials, day: String) -> Data {
    let kDate = hmac(Data("AWS4\(credentials.secretKey)".utf8), Data(day.utf8))
    let kRegion = hmac(kDate, Data(credentials.region.utf8))
    let kService = hmac(kRegion, Data(service.utf8))
    return hmac(kService, Data("aws4_request".utf8))
  }

  static func hmac(_ key: Data, _ message: Data) -> Data {
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    key.withUnsafeBytes { keyBytes in
      message.withUnsafeBytes { messageBytes in
        CCHmac(
          CCHmacAlgorithm(kCCHmacAlgSHA256), keyBytes.baseAddress, key.count,
          messageBytes.baseAddress, message.count, &digest)
      }
    }
    return Data(digest)
  }

  static func sha256(_ data: Data) -> Data {
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
    return Data(digest)
  }

  /// SHA-256 of a file, read in slices (an upload body that is signed).
  static func sha256(ofFile url: URL) throws -> Data {
    let handle = try SpecialFile.openRegularFile(url)
    defer { try? handle.close() }
    var context = CC_SHA256_CTX()
    CC_SHA256_Init(&context)
    while let chunk = try handle.read(upToCount: DuplicateScanner.readSlice), !chunk.isEmpty {
      chunk.withUnsafeBytes { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
    }
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&digest, &context)
    return Data(digest)
  }

  static func hex(_ data: Data) -> String { Hex.lowercase(Array(data)) }
}
