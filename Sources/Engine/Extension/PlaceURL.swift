import Foundation

/// A place that is not a folder: Recents, Shared, a tag,
/// a file server's shared folders. `place:///recents`, `place:///shared`,
/// `place:///tag/<name>`, `place:///server/<scheme>/<host>`. Listed by
/// `PlaceProvider`; the items keep their real URLs.
public enum Place: Equatable, Sendable {
  case recents
  case shared
  case airDrop
  case tag(String)
  /// An SMB or AFP server found nearby or typed: its shares, as folders.
  case server(scheme: String, host: String)

  public var title: String {
    switch self {
    case .recents: return String(localized: "Recents")
    case .shared: return String(localized: "Shared")
    case .airDrop: return String(localized: "AirDrop")
    case .tag(let name): return name
    case .server(_, let host): return NetworkServer.displayName(ofHost: host)
    }
  }
}

public enum PlaceURL {
  public static let scheme = "place"

  public static func url(for place: Place) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = ""
    switch place {
    case .recents: components.path = "/recents"
    case .shared: components.path = "/shared"
    case .airDrop: components.path = "/airdrop"
    case .tag(let name): components.path = "/tag/" + name
    case .server(let scheme, let host):
      guard NetworkServer.listedSchemes.contains(scheme), !host.isEmpty, !host.contains("/")
      else { return nil }
      components.path = "/server/\(scheme)/\(host)"
    }
    return components.url
  }

  public static func isPlaceURL(_ url: URL) -> Bool { url.scheme == scheme }

  public static func place(of url: URL) -> Place? {
    guard isPlaceURL(url) else { return nil }
    let path = url.path
    if path == "/recents" { return .recents }
    if path == "/shared" { return .shared }
    if path == "/airdrop" { return .airDrop }
    let serverPrefix = "/server/"
    if path.hasPrefix(serverPrefix) {
      let parts = path.dropFirst(serverPrefix.count).split(
        separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, NetworkServer.listedSchemes.contains(String(parts[0])),
        !parts[1].isEmpty, !parts[1].contains("/")
      else { return nil }
      return .server(scheme: String(parts[0]), host: String(parts[1]))
    }
    let tagPrefix = "/tag/"
    guard path.hasPrefix(tagPrefix), path.count > tagPrefix.count else { return nil }
    return .tag(String(path.dropFirst(tagPrefix.count)))
  }
}

/// Lists a place: a tag's files and Recents through Spotlight, Shared by
/// asking iCloud which items of iCloud Drive are shared. Mutations of the
/// listed files go to the local provider: they are files on disk.
public struct PlaceProvider: FileSystemProvider {
  public let scheme = PlaceURL.scheme
  /// A place with more items than this lists the first ones.
  public static let maxItems = 10_000
  /// Recents = files opened within this many days, unless the user chose another period.
  public static let defaultRecentDays = 30
  private let local = LocalFileSystemProvider()
  /// Read at every listing (Settings ▸ Sidebar can change it).
  private let recentDays: @Sendable () -> Int
  /// A server's shares as folder items (the app lists them through the
  /// system's network file plugins; tests pass their own).
  public typealias ServerLister =
    @Sendable (_ scheme: String, _ host: String) async throws -> [FileItem]
  private let listServer: ServerLister

  public init(
    recentDays: @escaping @Sendable () -> Int = { PlaceProvider.defaultRecentDays },
    listServer: @escaping ServerLister = { _, _ in
      throw FileSystemError.unsupported(String(localized: "Servers cannot be listed here."))
    }
  ) {
    self.recentDays = recentDays
    self.listServer = listServer
  }

  public func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] {
    switch PlaceURL.place(of: directory) {
    case .tag(let name):
      return try await collect(
        SpotlightSearch.tagged(name, in: StandardLocations.home, includeHidden: includeHidden))
    case .recents:
      let days = max(1, recentDays())
      let since = Date().addingTimeInterval(-TimeInterval(days) * 24 * 60 * 60)
      let predicate = NSPredicate(format: "%K >= %@", "kMDItemLastUsedDate", since as NSDate)
      let found = try await collect(
        SpotlightSearch.matching(
          predicate, in: StandardLocations.home, includeHidden: includeHidden))
      return found.filter { !$0.isDirectory }  // documents, not folders or apps
    case .shared:
      return await Task.detached(priority: .userInitiated) {
        SharedItems.find(in: CloudDrive.drive, includeHidden: includeHidden)
      }.value
    case .airDrop:
      return []  // a drop zone, not a listing (PaneView draws it)
    case .server(let scheme, let host):
      return try await listServer(scheme, host)
    case nil:
      throw FileSystemError.noProvider(scheme: scheme)
    }
  }

  private func collect(_ stream: AsyncThrowingStream<SearchEvent, Error>) async throws -> [FileItem]
  {
    var items: [FileItem] = []
    for try await event in stream {
      guard case .matches(let batch, _) = event else { continue }
      items += batch
      if items.count >= Self.maxItems { break }
    }
    return Array(items.prefix(Self.maxItems))
  }

  public func rename(_ url: URL, to name: String) async throws -> URL {
    try await local.rename(url, to: name)
  }
  public func trash(_ urls: [URL]) async throws -> [TrashRecord] { try await local.trash(urls) }
  public func deletePermanently(_ urls: [URL]) async throws {
    try await local.deletePermanently(urls)
  }
  public func createFolder(in dir: URL, name: String) async throws -> URL {
    throw FileSystemError.unsupported(
      String(localized: "This is not a folder: nothing can be created in it."))
  }
  public func copy(_ sources: [URL], into dir: URL) async throws -> [URL] {
    try await local.copy(sources, into: dir)
  }
  public func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] {
    try await local.move(sources, into: dir)
  }
}

/// Shared: the items of iCloud Drive shared by you or with you.
/// A shared folder counts once (its contents are not listed on their own).
public enum SharedItems {
  /// iCloud Drive can be large: the walk stops after this many entries.
  public static let maxVisited = 100_000

  public static func find(
    in root: URL, includeHidden: Bool,
    isShared: (URL) -> Bool = {
      (try? $0.resourceValues(forKeys: [.ubiquitousItemIsSharedKey]))?.ubiquitousItemIsShared
        == true
    }
  ) -> [FileItem] {
    var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
    if !includeHidden { options.insert(.skipsHiddenFiles) }
    guard
      let walker = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: DirectoryLoader.searchResourceKeys,
        options: options, errorHandler: { _, _ in true })
    else { return [] }
    var found: [FileItem] = []
    var visited = 0
    for case let url as URL in walker {
      visited += 1
      if visited > maxVisited
        || (visited.isMultiple(of: Cooperative.cancellationStride) && Task.isCancelled)
      {
        break
      }
      guard isShared(url),
        let values = try? url.resourceValues(forKeys: Set(DirectoryLoader.searchResourceKeys))
      else { continue }
      found.append(DirectoryLoader.item(url, values: values))
      if values.isDirectory == true { walker.skipDescendants() }
    }
    return found
  }
}
