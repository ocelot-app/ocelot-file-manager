import Foundation
import UniformTypeIdentifiers

/// Resolves a pane URL to the client of the saved server that holds it.
/// One instance per scheme pair (`davs`, `dav`) shares the lookup.
final class WebDAVClients: @unchecked Sendable {
  typealias Resolver = @Sendable (URL) throws -> WebDAVClient

  typealias RootCheck = @Sendable (URL) -> Bool

  private let lock = NSLock()
  // Guarded by `lock`.
  private var resolver: Resolver = { url in throw RemoteError.noServer(RemoteURL.host(of: url)) }
  private var rootCheck: RootCheck = { RemoteURL.isRoot($0) }

  func install(_ resolver: @escaping Resolver, isRoot: @escaping RootCheck) {
    lock.lock()
    defer { lock.unlock() }
    self.resolver = resolver
    rootCheck = isRoot
  }

  func client(for url: URL) throws -> WebDAVClient {
    lock.lock()
    let current = resolver
    lock.unlock()
    return try current(url)
  }

  func isRoot(_ url: URL) -> Bool {
    lock.lock()
    let current = rootCheck
    lock.unlock()
    return current(url)
  }
}

/// WebDAV folders of saved servers: `davs://host/path` over
/// https, `dav://host/path` over http (only on servers that allowed it).
struct WebDAVProvider: FileSystemProvider {
  static let scheme = "davs"
  static let insecureScheme = "dav"

  let scheme: String
  let clients: WebDAVClients
  let cache: RemoteCache

  init(
    scheme: String = WebDAVProvider.scheme, clients: WebDAVClients,
    cache: RemoteCache = RemoteCache()
  ) {
    self.scheme = scheme
    self.clients = clients
    self.cache = cache
  }

  var isRemote: Bool { true }

  func isRoot(_ url: URL) -> Bool { clients.isRoot(url) }

  // MARK: URLs

  /// `davs://host/a/b` → `https://host/a/b`.
  static func httpURL(for url: URL) throws -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw RemoteError.malformedResponse(url.absoluteString)
    }
    components.scheme = url.scheme == insecureScheme ? "http" : "https"
    guard let http = components.url else { throw RemoteError.malformedResponse(url.absoluteString) }
    return http
  }

  // MARK: Listing

  func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] {
    let client = try clients.client(for: directory)
    let entries = try await client.list(try Self.httpURL(for: RemoteTransfers.folderURL(directory)))
    return entries.compactMap { entry -> FileItem? in
      let name = entry.name
      guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
      let hidden = name.hasPrefix(".")
      if hidden && !includeHidden { return nil }
      let url = RemoteTransfers.folderURL(directory).appendingPathComponent(
        name, isDirectory: entry.isCollection)
      let type =
        entry.isCollection
        ? nil
        : (UTType(filenameExtension: (name as NSString).pathExtension)?.identifier
          ?? entry.contentType.flatMap { UTType(mimeType: $0)?.identifier })
      return FileItem(
        url: url, name: name, isDirectory: entry.isCollection, isHidden: hidden,
        size: entry.isCollection ? nil : entry.size, modified: entry.modified,
        contentTypeIdentifier: type)
    }
  }

  /// One PROPFIND Depth 0 instead of the whole listing: the folder's ETag,
  /// else its date (Apache's mod_dav dates a collection when entries come
  /// and go). Nil when the server gives neither, or the request fails.
  func folderStamp(_ url: URL) async -> String? {
    guard let client = try? clients.client(for: url),
      let http = try? Self.httpURL(for: RemoteTransfers.folderURL(url)),
      let entry = try? await client.stat(http).entry
    else { return nil }
    return entry.etag ?? entry.modifiedText
  }

  func directoryStats(_ url: URL) async throws -> FSAccess.DirectoryStats {
    let client = try clients.client(for: url)
    let (_, quota) = try await client.stat(try Self.httpURL(for: RemoteTransfers.folderURL(url)))
    var stats = FSAccess.DirectoryStats()
    stats.isWritable = true
    // Server-sent numbers: negative or overflowing values mean "unknown", never a trap.
    stats.availableCapacity = quota.available.flatMap { $0 >= 0 ? $0 : nil }
    if let available = stats.availableCapacity, let used = quota.used, used >= 0 {
      let (total, overflow) = available.addingReportingOverflow(used)
      if !overflow { stats.totalCapacity = total }
    }
    return stats
  }

  // MARK: Names

  /// A free name in `dir` for `name`, keep-both numbered when taken.
  private func uniqueURL(for name: String, in dir: URL, isDirectory: Bool, client: WebDAVClient)
    async throws -> URL
  {
    let listing = try await client.list(try Self.httpURL(for: RemoteTransfers.folderURL(dir)))
    return RemoteTransfers.uniqueURL(
      for: name, in: dir, isDirectory: isDirectory, taken: Set(listing.map(\.name)))
  }

  // MARK: Mutations

  /// The folder a saved server opens at is the whole of what it shares:
  /// one request on it would delete or move everything there.
  private func refuseRoot(_ url: URL) throws {
    guard isRoot(url) else { return }
    throw FileSystemError.unsupported(
      String(localized: "The server’s top folder can’t be renamed, moved or deleted."))
  }

  func rename(_ url: URL, to name: String) async throws -> URL {
    try FileOperations.validate(name: name)
    try refuseRoot(url)
    guard name != url.lastPathComponent else { return url }
    let client = try clients.client(for: url)
    let target = url.deletingLastPathComponent().appendingPathComponent(
      name, isDirectory: url.hasDirectoryPath)
    try await client.move(try Self.httpURL(for: url), to: try Self.httpURL(for: target))
    return target
  }

  /// A server has no Trash: the pane asks about deleting permanently instead.
  func trash(_ urls: [URL]) async throws -> [TrashRecord] {
    try RemoteTransfers.refuseTrash(urls)
  }

  func deletePermanently(_ urls: [URL]) async throws {
    for url in urls { try refuseRoot(url) }
    for url in urls {
      let client = try clients.client(for: url)
      try await client.delete(try Self.httpURL(for: url))
    }
  }

  func createFolder(in dir: URL, name: String) async throws -> URL {
    try FileOperations.validate(name: name)
    let client = try clients.client(for: dir)
    let target = try await uniqueURL(for: name, in: dir, isDirectory: true, client: client)
    try await client.makeCollection(try Self.httpURL(for: target))
    return target
  }

  func createFile(in dir: URL, name: String, contents: Data) async throws -> URL {
    try FileOperations.validate(name: name)
    let client = try clients.client(for: dir)
    let target = try await uniqueURL(for: name, in: dir, isDirectory: false, client: client)
    try await client.put(contents, to: try Self.httpURL(for: target))
    return target
  }

  func copy(_ sources: [URL], into dir: URL) async throws -> [URL] {
    let client = try clients.client(for: dir)
    var created: [URL] = []
    for source in sources {
      let target = try await uniqueURL(
        for: source.lastPathComponent, in: dir, isDirectory: source.hasDirectoryPath, client: client
      )
      try await client.copy(try Self.httpURL(for: source), to: try Self.httpURL(for: target))
      created.append(target)
    }
    return created
  }

  func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] {
    let client = try clients.client(for: dir)
    for source in sources { try refuseRoot(source) }
    var moved: [MoveRecord] = []
    for source in sources {
      if source.deletingLastPathComponent().path == RemoteTransfers.folderURL(dir).path { continue }
      let target = try await uniqueURL(
        for: source.lastPathComponent, in: dir, isDirectory: source.hasDirectoryPath, client: client
      )
      try await client.move(try Self.httpURL(for: source), to: try Self.httpURL(for: target))
      moved.append(MoveRecord(from: source, to: target))
    }
    return moved
  }

  // MARK: Transfers

  func localCopy(_ url: URL) async throws -> LocalCopy {
    let client = try clients.client(for: url)
    let local = try cache.prepareDownloadURL(for: url)
    var walk = RemoteTransfers.DownloadWalk()
    try await RemoteTransfers.download(
      url, to: local, walk: &walk, list: { try await list($0, includeHidden: true) },
      fetchFile: { remote, local in
        try await client.download(try Self.httpURL(for: remote), to: local)
      }, sizeOnServer: { try await version(of: $0).size })
    // A server is the internet's: Gatekeeper checks what comes from it.
    try QuarantineMark.put(QuarantineMark.download(from: url), onTree: local)
    return LocalCopy(url: local, renamed: walk.renamed)
  }

  /// Folders become collections, files PUTs; links are not followed.
  func upload(_ local: URL, into dir: URL, progress: @escaping @Sendable (Int, Int) -> Void)
    async throws -> URL
  {
    let client = try clients.client(for: dir)
    let isDirectory = (try? local.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    let target = try await uniqueURL(
      for: local.lastPathComponent, in: dir, isDirectory: isDirectory, client: client)
    let total = isDirectory ? ConflictScanner.itemCount(local, isDirectory: true, atomic: false) : 1
    var done = 0
    try await RemoteTransfers.upload(
      local, to: target,
      makeFolder: { try await client.makeCollection(try Self.httpURL(for: $0)) },
      putFile: { file, target in try await client.upload(file, to: try Self.httpURL(for: target)) },
      advance: {
        done += 1
        progress(done, total)
      })
    return target
  }
}
