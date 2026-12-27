import Foundation

/// The few S3 XML shapes Ocelot reads, through XMLParser: ListAllMyBuckets,
/// ListBucketResult, Error, InitiateMultipartUploadResult. Text is bounded.
enum S3XML {
  struct Page: Equatable {
    var folders: [String] = []
    var objects: [S3Client.Object] = []
    var nextToken: String?
    /// The service says that more keys follow this page.
    var isTruncated = false
  }

  struct Failure: Equatable {
    let code: String
    let message: String
  }

  static let maxTextLength = 8_192

  static func listing(in data: Data) throws -> Page {
    let tree = try parse(data)
    guard tree.name == "ListBucketResult" else {
      throw RemoteError.malformedResponse("expected ListBucketResult, got \(tree.name)")
    }
    var page = Page()
    for child in tree.children {
      switch child.name {
      case "CommonPrefixes":
        if let prefix = child.text(of: "Prefix") { page.folders.append(prefix) }
      case "Contents":
        guard let key = child.text(of: "Key") else { continue }
        page.objects.append(
          S3Client.Object(
            key: key, size: Int64(child.text(of: "Size") ?? "") ?? 0,
            modified: child.text(of: "LastModified").flatMap {
              iso8601.date(from: $0) ?? iso8601Plain.date(from: $0)
            }, etag: child.text(of: "ETag")))
      case "NextContinuationToken":
        page.nextToken = child.text
      case "IsTruncated":
        page.isTruncated = child.text.lowercased() == "true"
      default: break
      }
    }
    return page
  }

  static func buckets(in data: Data) throws -> [String] {
    let tree = try parse(data)
    guard tree.name == "ListAllMyBucketsResult" else {
      throw RemoteError.malformedResponse("expected ListAllMyBucketsResult")
    }
    return tree.children.first { $0.name == "Buckets" }?.children.compactMap { $0.text(of: "Name") }
      ?? []
  }

  static func uploadID(in data: Data) throws -> String {
    let tree = try parse(data)
    guard let id = tree.text(of: "UploadId"), !id.isEmpty else {
      throw RemoteError.malformedResponse("no UploadId")
    }
    return id
  }

  /// Nil when the body is not an S3 error document.
  static func error(in data: Data) -> Failure? {
    guard !data.isEmpty, let tree = try? parse(data), tree.name == "Error" else { return nil }
    return Failure(code: tree.text(of: "Code") ?? "", message: tree.text(of: "Message") ?? "")
  }

  static func completeMultipart(etags: [String]) -> Data {
    var xml = "<CompleteMultipartUpload>"
    for (index, etag) in etags.enumerated() {
      let escaped = etag.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
        of: "<", with: "&lt;")
      xml += "<Part><PartNumber>\(index + 1)</PartNumber><ETag>\(escaped)</ETag></Part>"
    }
    xml += "</CompleteMultipartUpload>"
    return Data(xml.utf8)
  }

  private static let iso8601: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  private static let iso8601Plain = ISO8601DateFormatter()

  // MARK: A small element tree

  final class Node {
    let name: String
    var text = ""
    var children: [Node] = []
    init(name: String) { self.name = name }

    func text(of child: String) -> String? { children.first { $0.name == child }?.text }
  }

  static func parse(_ data: Data) throws -> Node {
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    let delegate = TreeDelegate()
    parser.delegate = delegate
    guard parser.parse(), let root = delegate.root else {
      throw RemoteError.malformedResponse(parser.parserError?.localizedDescription ?? "invalid XML")
    }
    return root
  }

  private final class TreeDelegate: NSObject, XMLParserDelegate {
    var root: Node?
    private var stack: [Node] = []

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?,
      attributes: [String: String] = [:]
    ) {
      let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
      let node = Node(name: local)
      if let parent = stack.last { parent.children.append(node) } else { root = node }
      stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      guard let node = stack.last, node.text.count < S3XML.maxTextLength else { return }
      node.text += string
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      stack.last?.text = stack.last?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      stack.removeLast()
    }
  }
}
