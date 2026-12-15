import Foundation

/// `archive:///abs/path/file.zip!/inner/dir` — a location inside an archive.
/// The part before the FIRST `!/` is the archive file, the rest the inner
/// path (`""` = the archive root). `url.path` of such a URL is
/// `/abs/path/file.zip!/inner/dir`, unique per entry, so `FileItem.id` works
/// unchanged. Non-file URLs are untouched by `standardizedFileURL`, which is
/// what the pane relies on.
public enum ArchiveURL {
  public static let scheme = "archive"
  public static let separator = "!/"

  public struct Location: Equatable, Sendable {
    public let archiveFile: URL
    /// Normalized inner path without leading or trailing slashes; "" for the root.
    public let innerPath: String
    public var isRoot: Bool { innerPath.isEmpty }
    public var name: String {
      innerPath.isEmpty
        ? archiveFile.lastPathComponent : String(innerPath.split(separator: "/").last ?? "")
    }
  }

  public static func isArchiveURL(_ url: URL) -> Bool { url.scheme == scheme }

  public static func root(of archiveFile: URL) -> URL {
    url(archiveFile: archiveFile, innerPath: "")
  }

  public static func url(archiveFile: URL, innerPath: String) -> URL {
    let inner = innerPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    var components = URLComponents()
    components.scheme = scheme
    components.host = ""
    // The separator is the only literal "!" in the encoded path: a "!" in the
    // archive's own path (`Important!/a.zip`) is percent-encoded, so the split
    // in `location(of:)` cannot land inside the file part.
    components.percentEncodedPath =
      encodedFilePart(archiveFile.standardizedFileURL.path) + separator + encodedInnerPart(inner)
    return components.url ?? URL(fileURLWithPath: archiveFile.path + separator + inner)
  }

  private static func encodedFilePart(_ path: String) -> String {
    path.addingPercentEncoding(withAllowedCharacters: filePartAllowed) ?? path
  }

  private static func encodedInnerPart(_ inner: String) -> String {
    inner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? inner
  }

  /// Path characters minus "!" (the separator) — `decodedPath` undoes it.
  private static let filePartAllowed: CharacterSet = {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "!")
    return allowed
  }()

  public static func location(of url: URL) -> Location? {
    guard isArchiveURL(url) else { return nil }
    // The encoded form: the file part has no literal "!" when the URL was
    // built here; `URL.path` would have decoded one back in.
    let path = url.path(percentEncoded: true)
    let encodedFile: String
    let encodedInner: String
    if let range = path.range(of: separator) {
      encodedFile = String(path[..<range.lowerBound])
      encodedInner = String(path[range.upperBound...])
    } else if path.hasSuffix("!") {
      encodedFile = String(path.dropLast())
      encodedInner = ""
    } else {
      return nil
    }
    let file = encodedFile.removingPercentEncoding ?? encodedFile
    let inner = (encodedInner.removingPercentEncoding ?? encodedInner).trimmingCharacters(
      in: CharacterSet(charactersIn: "/"))
    guard file.hasPrefix("/") else { return nil }
    return Location(archiveFile: URL(fileURLWithPath: file), innerPath: inner)
  }

  /// Inner parent, or the archive's own folder (a file URL) when at the root.
  public static func parent(of url: URL) -> URL? {
    guard let location = location(of: url) else { return nil }
    if location.isRoot { return location.archiveFile.deletingLastPathComponent() }
    let components = location.innerPath.split(separator: "/").dropLast()
    return self.url(archiveFile: location.archiveFile, innerPath: components.joined(separator: "/"))
  }

  public static func name(of url: URL) -> String {
    location(of: url)?.name ?? url.lastPathComponent
  }

  /// Child URL for an inner path (relative to the archive root).
  public static func child(of location: Location, innerPath: String) -> URL {
    url(archiveFile: location.archiveFile, innerPath: innerPath)
  }
}
