import Foundation
import UniformTypeIdentifiers

/// Resolves a pane URL (`s3://<server slug>/…`) to the server's client and
/// the bucket it was saved with (nil: the server lists every bucket).
final class S3Clients: @unchecked Sendable {
  struct Resolved: Sendable {
    let client: S3Client
    let fixedBucket: String?
  }
  typealias Resolver = @Sendable (URL) throws -> Resolved

  private let lock = NSLock()
  // Guarded by `lock`.
  private var resolver: Resolver = { url in throw RemoteError.noServer(RemoteURL.host(of: url)) }

  func install(_ resolver: @escaping Resolver) {
    lock.lock()
    defer { lock.unlock() }
    self.resolver = resolver
  }

  func resolve(_ url: URL) throws -> Resolved {
    lock.lock()
    let current = resolver
    lock.unlock()
    return try current(url)
  }
}

/// S3 and S3-compatible storage as folders. A bucket is a folder;
/// inside it keys are split on "/"; a "folder" that holds nothing is a
/// zero-byte key ending in "/". Rename and move copy the keys and delete
/// the originals (a folder = every key under it).
struct S3Provider: FileSystemProvider {
  static let scheme = "s3"
  /// A folder with more keys than this is listed up to here.
  static let maxKeysPerFolder = S3Client.maxListedKeys

  let scheme: String = "s3"
  let clients: S3Clients
  let cache: RemoteCache

  init(clients: S3Clients, cache: RemoteCache = RemoteCache()) {
    self.clients = clients
    self.cache = cache
  }

  var isRemote: Bool { true }

  // MARK: Keys

  struct Location: Equatable {
    let client: S3Client
    /// Nil only at a server's root when it lists buckets.
    let bucket: String?
    /// "" at a bucket's root; a folder key ends in "/".
    let key: String

    static func == (a: Location, b: Location) -> Bool { a.bucket == b.bucket && a.key == b.key }
  }

  func location(of url: URL) throws -> Location {
    let resolved = try clients.resolve(url)
    // `pathComponents` is decoded already: a second pass would turn the key
    // `My%20File.pdf` into another object's name.
    var components = Array(url.pathComponents.dropFirst())
    let bucket: String?
    if let fixed = resolved.fixedBucket {
      bucket = fixed
    } else {
      bucket = components.first
      if !components.isEmpty { components.removeFirst() }
    }
    var key = components.joined(separator: "/")
    if !key.isEmpty, url.hasDirectoryPath { key += "/" }
    return Location(client: resolved.client, bucket: bucket, key: key)
  }

  /// Asked for menus on the main thread, so only a server's root looks the
  /// server up. An unknown server keeps the commands: they then say why.
  func changesItems(in folder: URL) -> Bool {
    guard folder.pathComponents.allSatisfy({ $0 == "/" }) else { return true }
    guard let resolved = try? clients.resolve(folder) else { return true }
    return resolved.fixedBucket != nil
  }

  // MARK: Listing

  func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] {
    let location = try location(of: directory)
    let folder = RemoteTransfers.folderURL(directory)
    guard let bucket = location.bucket else {
      return try await location.client.listBuckets().map { name in
        FileItem(
          url: folder.appendingPathComponent(name, isDirectory: true), name: name, isDirectory: true
        )
      }
    }
    let listing = try await location.client.list(bucket: bucket, prefix: location.key)
    var items: [FileItem] = []
    for prefix in listing.folders.prefix(Self.maxKeysPerFolder) {
      let name = Self.lastComponent(of: prefix)
      guard Self.isListable(name, includeHidden: includeHidden) else { continue }
      items.append(
        FileItem(
          url: folder.appendingPathComponent(name, isDirectory: true), name: name, isDirectory: true
        ))
    }
    for object in listing.objects.prefix(Self.maxKeysPerFolder) {
      let name = Self.lastComponent(of: object.key)
      guard Self.isListable(name, includeHidden: includeHidden) else { continue }
      let type = UTType(filenameExtension: (name as NSString).pathExtension)?.identifier
      items.append(
        FileItem(
          url: folder.appendingPathComponent(name, isDirectory: false), name: name,
          isDirectory: false,
          isHidden: name.hasPrefix("."), size: object.size, modified: object.modified,
          contentTypeIdentifier: type))
    }
    return items
  }

  /// Cut at the `/` code point, not the character: a key may put a
  /// combining mark right after a slash, and the two then read as one
  /// character that is no slash.
  static func lastComponent(of key: String) -> String {
    var scalars = Substring.UnicodeScalarView(key.unicodeScalars)
    if scalars.last == "/" { scalars.removeLast() }
    guard let last = scalars.split(separator: "/", omittingEmptySubsequences: false).last else {
      return String(scalars)
    }
    return String(last)
  }

  /// What follows `prefix` in `key`, or nil when the key is not under it.
  /// Compared and cut by bytes, as the service does: by characters, a mark
  /// after the prefix's last slash would make the key look foreign, or be
  /// cut off the name.
  static func suffix(of key: String, under prefix: String) -> String? {
    guard key.utf8.starts(with: prefix.utf8) else { return nil }
    return String(decoding: key.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
  }

  /// A key segment that can be a file name: `.` and `..` would name the
  /// folder itself or its parent, on the server and in a local copy.
  static func isListable(_ name: String, includeHidden: Bool) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/")
      && (includeHidden || !name.hasPrefix("."))
  }

  func directoryStats(_ url: URL) async throws -> FSAccess.DirectoryStats {
    var stats = FSAccess.DirectoryStats()
    stats.isWritable = (try? location(of: url).bucket) != nil
    return stats
  }

  // MARK: Names

  private func uniqueURL(for name: String, in dir: URL, isDirectory: Bool) async throws -> URL {
    let taken = Set(try await list(dir, includeHidden: true).map(\.name))
    return RemoteTransfers.uniqueURL(for: name, in: dir, isDirectory: isDirectory, taken: taken)
  }

  func needBucket(_ location: Location) throws -> String {
    guard let bucket = location.bucket else {
      throw FileSystemError.unsupported(
        String(localized: "Buckets are managed in the storage provider’s console, not here."))
    }
    return bucket
  }

  // MARK: Mutations

  func rename(_ url: URL, to name: String) async throws -> URL {
    try FileOperations.validate(name: name)
    guard name != url.lastPathComponent else { return url }
    let target = url.deletingLastPathComponent().appendingPathComponent(
      name, isDirectory: url.hasDirectoryPath)
    let taken = try await list(url.deletingLastPathComponent(), includeHidden: true).map(\.name)
    guard !taken.contains(name) else { throw RemoteError.exists(name) }
    try await relocate(url, to: target, keepSource: false)
    return target
  }

  func trash(_ urls: [URL]) async throws -> [TrashRecord] {
    try RemoteTransfers.refuseTrash(urls)
  }

  /// Only the objects as listed: one written since stays, and is named.
  func deletePermanently(_ urls: [URL]) async throws {
    for url in urls {
      let location = try location(of: url)
      let bucket = try needBucket(location)
      var changed = false
      for object in try await objects(of: location, bucket: bucket) {
        try Task.checkCancellation()
        let deleted = try await location.client.delete(
          bucket: bucket, key: object.key, etag: object.etag)
        if !deleted { changed = true }
      }
      if changed { throw RemoteError.changedMeanwhile(url.lastPathComponent) }
    }
  }

  /// The object itself, or every object under a folder (the marker
  /// included), each with the ETag that later changes are checked against.
  private func objects(of location: Location, bucket: String) async throws -> [S3Client.Object] {
    // No key: the bucket itself. A request on it would delete the bucket.
    guard !location.key.isEmpty else {
      throw FileSystemError.unsupported(
        String(localized: "Buckets are managed in the storage provider’s console, not here."))
    }
    guard location.key.hasSuffix("/") else {
      let etag = try await location.client.etag(bucket: bucket, key: location.key)
      return [S3Client.Object(key: location.key, size: 0, modified: nil, etag: etag)]
    }
    return try await location.client.keys(bucket: bucket, under: location.key)
  }

  func createFolder(in dir: URL, name: String) async throws -> URL {
    try FileOperations.validate(name: name)
    let target = try await uniqueURL(for: name, in: dir, isDirectory: true)
    let location = try location(of: target)
    try await location.client.put(
      bucket: try needBucket(location), key: location.key, data: Data())
    return target
  }

  func createFile(in dir: URL, name: String, contents: Data) async throws -> URL {
    try FileOperations.validate(name: name)
    let target = try await uniqueURL(for: name, in: dir, isDirectory: false)
    let location = try location(of: target)
    try await location.client.put(
      bucket: try needBucket(location), key: location.key, data: contents)
    return target
  }

  func copy(_ sources: [URL], into dir: URL) async throws -> [URL] {
    var created: [URL] = []
    for source in sources {
      let target = try await uniqueURL(
        for: source.lastPathComponent, in: dir, isDirectory: source.hasDirectoryPath)
      try await relocate(source, to: target, keepSource: true)
      created.append(target)
    }
    return created
  }

  func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] {
    var moved: [MoveRecord] = []
    for source in sources {
      if source.deletingLastPathComponent().path == RemoteTransfers.folderURL(dir).path { continue }
      let target = try await uniqueURL(
        for: source.lastPathComponent, in: dir, isDirectory: source.hasDirectoryPath)
      try await relocate(source, to: target, keepSource: false)
      moved.append(MoveRecord(from: source, to: target))
    }
    return moved
  }

  /// CopyObject per key, then DeleteObject for a move; a folder's keys are
  /// rewritten under the new prefix. Copies land before anything is
  /// deleted. Each copy takes only the version listed and only onto a free
  /// key; each delete removes only that version: an object written in
  /// between stays where it is (S3 has no rename to make this one step).
  private func relocate(_ source: URL, to target: URL, keepSource: Bool) async throws {
    let from = try location(of: source)
    let to = try location(of: target)
    let bucket = try needBucket(from)
    guard to.bucket == bucket else {
      throw FileSystemError.unsupported(String(localized: "Objects stay within their bucket."))
    }
    let objects = try await objects(of: from, bucket: bucket)
    for object in objects {
      try Task.checkCancellation()
      guard let suffix = Self.suffix(of: object.key, under: from.key) else {
        throw RemoteError.malformedResponse("\(object.key) is not under \(from.key)")
      }
      try await from.client.copy(
        bucket: bucket, from: object.key, to: to.key + suffix, sourceETag: object.etag)
    }
    guard !keepSource else { return }
    var changed = false
    for object in objects {
      let deleted = try await from.client.delete(
        bucket: bucket, key: object.key, etag: object.etag)
      if !deleted { changed = true }
    }
    if changed { throw RemoteError.changedMeanwhile(source.lastPathComponent) }
  }

  // MARK: Transfers

  func localCopy(_ url: URL) async throws -> LocalCopy {
    let local = try cache.prepareDownloadURL(for: url)
    var walk = RemoteTransfers.DownloadWalk()
    try await RemoteTransfers.download(
      url, to: local, walk: &walk, list: { try await list($0, includeHidden: true) },
      fetchFile: { remote, local in
        let location = try location(of: remote)
        return try await location.client.download(
          bucket: try needBucket(location), key: location.key, to: local)
      }, sizeOnServer: { try await version(of: $0).size })
    // A server is the internet's: Gatekeeper checks what comes from it.
    try QuarantineMark.put(QuarantineMark.download(from: url), onTree: local)
    return LocalCopy(url: local, renamed: walk.renamed)
  }

  /// A folder is an empty object at its key ending in "/"; links are not followed.
  func upload(_ local: URL, into dir: URL, progress: @escaping @Sendable (Int, Int) -> Void)
    async throws -> URL
  {
    let isDirectory = (try? local.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    let target = try await uniqueURL(
      for: local.lastPathComponent, in: dir, isDirectory: isDirectory)
    let total = isDirectory ? ConflictScanner.itemCount(local, isDirectory: true, atomic: false) : 1
    var done = 0
    try await RemoteTransfers.upload(
      local, to: target,
      makeFolder: { folder in
        let location = try location(of: folder)
        let bucket = try needBucket(location)
        try await location.client.put(bucket: bucket, key: location.key, data: Data())
      },
      putFile: { file, target in
        let location = try location(of: target)
        let bucket = try needBucket(location)
        try await location.client.putFile(bucket: bucket, key: location.key, file: file)
      },
      advance: {
        done += 1
        progress(done, total)
      })
    return target
  }
}
