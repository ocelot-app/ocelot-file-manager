import Foundation

/// URLs of remote servers: any scheme that is neither a file on
/// disk nor an archive entry. The host names the server; the path is the
/// folder on it. Providers decide what a scheme means; the UI only needs to
/// tell a remote folder from a local one.
public enum RemoteURL {
  public static func isRemote(_ url: URL) -> Bool {
    !url.isFileURL && !ArchiveURL.isArchiveURL(url) && !PlaceURL.isPlaceURL(url)
  }

  /// The server, as shown in titles and the breadcrumb.
  public static func host(of url: URL) -> String {
    url.host ?? url.scheme ?? ""
  }

  /// The server's top folder.
  public static func root(of url: URL) -> URL {
    var components = URLComponents()
    components.scheme = url.scheme
    components.host = url.host
    components.port = url.port
    components.path = "/"
    return components.url ?? url
  }

  public static func isRoot(_ url: URL) -> Bool {
    url.path.isEmpty || url.path == "/"
  }

  /// The folder above; nil at the server's root.
  public static func parent(of url: URL) -> URL? {
    guard !isRoot(url) else { return nil }
    let parent = url.deletingLastPathComponent()
    return isRoot(parent) ? root(of: url) : parent
  }

  /// Breadcrumb segments: the server, then every folder down to `url`.
  public static func segments(of url: URL) -> [(url: URL, title: String)] {
    var result = [(url: root(of: url), title: host(of: url))]
    var current = root(of: url)
    for component in url.pathComponents.dropFirst() where !component.isEmpty {
      current = current.appendingPathComponent(component, isDirectory: true)
      result.append((url: current, title: component))
    }
    return result
  }
}
