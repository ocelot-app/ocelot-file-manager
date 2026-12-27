import Foundation

/// Parses a PROPFIND `multistatus` with Foundation's XMLParser: one entry
/// per `response`; properties count only from a `propstat` whose status is
/// 200. Namespaces vary between servers (`D:`, `d:`, none); elements are
/// matched by local name. Hostile input is bounded: entry count, text length.
/// An entry's name is the last segment of its `href`: that is the URL later
/// requests (DELETE, MOVE) go to, while `displayname` is free text anyone
/// with write access could point at another file.
enum WebDAVMultistatus {
  struct Parsed {
    let entries: [WebDAVClient.Entry]
    let quota: WebDAVClient.Quota
  }

  /// A property value longer than this is not a name or a number.
  static let maxTextLength = 8_192

  static func parse(_ data: Data, maxEntries: Int) throws -> [WebDAVClient.Entry] {
    try parseWithQuota(data, maxEntries: maxEntries).entries
  }

  static func parseWithQuota(_ data: Data, maxEntries: Int) throws -> Parsed {
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    let delegate = Delegate(maxEntries: maxEntries)
    parser.delegate = delegate
    guard parser.parse() || delegate.stoppedAtLimit else {
      throw RemoteError.malformedResponse(parser.parserError?.localizedDescription ?? "invalid XML")
    }
    guard delegate.sawMultistatus else { throw RemoteError.malformedResponse("not a multistatus") }
    return Parsed(
      entries: delegate.entries,
      quota: WebDAVClient.Quota(available: delegate.quotaAvailable, used: delegate.quotaUsed))
  }

  /// A member that a DELETE, MOVE or COPY of a folder left as it was.
  struct MemberFailure: Equatable {
    let name: String
    let status: Int
  }

  /// The first member with a status that is no success in the 207 answer to
  /// a DELETE, MOVE or COPY; nil when every status is a success. Such an
  /// answer means that the request did a part of its work (RFC 4918, 9.6.1).
  static func firstFailure(in data: Data) throws -> MemberFailure? {
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    let delegate = FailureDelegate()
    parser.delegate = delegate
    guard parser.parse() || delegate.failure != nil else {
      throw RemoteError.malformedResponse(parser.parserError?.localizedDescription ?? "invalid XML")
    }
    if let failure = delegate.failure { return failure }
    // With no status to read, nothing says that the request was done.
    guard delegate.sawStatus else { throw RemoteError.malformedResponse("a 207 without a status") }
    return nil
  }

  /// The code of a status line ("HTTP/1.1 423 Locked").
  static func statusCode(in line: String) -> Int? {
    let parts = line.split(separator: " ")
    return parts.count >= 2 ? Int(parts[1]) : nil
  }

  /// The last segment of an href, decoded one time.
  static func name(ofHref href: String) -> String {
    var path = URL(string: href)?.path ?? href.removingPercentEncoding ?? href
    if path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return (path as NSString).lastPathComponent
  }

  static func date(from text: String) -> Date? {
    rfc1123.date(from: text) ?? iso8601.date(from: text)
  }

  private static let rfc1123: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter
  }()

  private static let iso8601 = ISO8601DateFormatter()

  /// The properties of one `propstat`, adopted by the response when the status is 200.
  private struct Props {
    var status = ""
    var isCollection = false
    var length = ""
    var modified = ""
    var contentType = ""
    var etag = ""
    var quotaAvailable = ""
    var quotaUsed = ""

    var isOK: Bool { status.contains(" 200") }
  }

  private final class Delegate: NSObject, XMLParserDelegate {
    let maxEntries: Int
    var entries: [WebDAVClient.Entry] = []
    var sawMultistatus = false
    var stoppedAtLimit = false
    var quotaAvailable: Int64?
    var quotaUsed: Int64?

    private var href = ""
    private var adopted = Props()
    private var current = Props()
    private var text = ""
    /// The elements open at this point of the document, outermost first.
    private var openElements: [String] = []

    init(maxEntries: Int) { self.maxEntries = maxEntries }

    private func local(_ qualified: String) -> String {
      qualified.split(separator: ":").last.map(String.init)?.lowercased() ?? qualified.lowercased()
    }

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?,
      attributes: [String: String] = [:]
    ) {
      let name = local(elementName)
      openElements.append(name)
      text = ""
      switch name {
      case "multistatus": sawMultistatus = true
      case "response":
        href = ""
        adopted = Props()
      case "propstat": current = Props()
      case "collection": if openElements.contains("resourcetype") { current.isCollection = true }
      default: break
      }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      let room = WebDAVMultistatus.maxTextLength - text.count
      guard room > 0 else { return }
      text += string.prefix(room)
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      let name = local(elementName)
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      let inPropstat = openElements.contains("propstat")
      switch name {
      case "href":
        if openElements.count >= 2, openElements[openElements.count - 2] == "response" {
          href = value
        }
      case "status": if inPropstat { current.status = value }
      case "getcontentlength": current.length = value
      case "getlastmodified": current.modified = value
      case "getcontenttype": current.contentType = value
      case "getetag": current.etag = value
      case "quota-available-bytes": current.quotaAvailable = value
      case "quota-used-bytes": current.quotaUsed = value
      case "propstat": if current.isOK { adopt(current) }
      case "response": finishResponse(parser)
      default: break
      }
      openElements.removeLast()
      text = ""
    }

    private func adopt(_ props: Props) {
      if props.isCollection { adopted.isCollection = true }
      if !props.length.isEmpty { adopted.length = props.length }
      if !props.modified.isEmpty { adopted.modified = props.modified }
      if !props.contentType.isEmpty { adopted.contentType = props.contentType }
      if !props.etag.isEmpty { adopted.etag = props.etag }
      if !props.quotaAvailable.isEmpty { adopted.quotaAvailable = props.quotaAvailable }
      if !props.quotaUsed.isEmpty { adopted.quotaUsed = props.quotaUsed }
    }

    private func finishResponse(_ parser: XMLParser) {
      guard !href.isEmpty else { return }
      // Decoded one time only: `URL.path` has done it, and a second pass
      // would turn the name "100%25.txt" into the name of another file.
      let name = WebDAVMultistatus.name(ofHref: href)
      entries.append(
        WebDAVClient.Entry(
          href: href, name: name, isCollection: adopted.isCollection,
          size: Int64(adopted.length), modified: WebDAVMultistatus.date(from: adopted.modified),
          contentType: adopted.contentType.isEmpty ? nil : adopted.contentType,
          etag: adopted.etag.isEmpty ? nil : adopted.etag,
          modifiedText: adopted.modified.isEmpty ? nil : adopted.modified))
      if !adopted.quotaAvailable.isEmpty { quotaAvailable = Int64(adopted.quotaAvailable) }
      if !adopted.quotaUsed.isEmpty { quotaUsed = Int64(adopted.quotaUsed) }
      if entries.count >= maxEntries {
        stoppedAtLimit = true
        parser.abortParsing()
      }
    }
  }

  /// Reads each `response` of a 207 answer up to the first status that is
  /// no success, and stops there.
  private final class FailureDelegate: NSObject, XMLParserDelegate {
    var failure: MemberFailure?
    var sawStatus = false

    private var href = ""
    private var statuses: [Int] = []
    private var text = ""

    private func local(_ qualified: String) -> String {
      qualified.split(separator: ":").last.map(String.init)?.lowercased() ?? qualified.lowercased()
    }

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String] = [:]
    ) {
      text = ""
      if local(elementName) == "response" {
        href = ""
        statuses = []
      }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      let room = WebDAVMultistatus.maxTextLength - text.count
      guard room > 0 else { return }
      text += string.prefix(room)
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      text = ""
      switch local(elementName) {
      case "href": if href.isEmpty { href = value }
      // A status that cannot be read is no success.
      case "status": statuses.append(WebDAVMultistatus.statusCode(in: value) ?? 0)
      case "response": finishResponse(parser)
      default: break
      }
    }

    private func finishResponse(_ parser: XMLParser) {
      if !statuses.isEmpty { sawStatus = true }
      guard let status = statuses.first(where: { !(200..<300).contains($0) }) else { return }
      failure = MemberFailure(name: WebDAVMultistatus.name(ofHref: href), status: status)
      parser.abortParsing()
    }
  }
}
