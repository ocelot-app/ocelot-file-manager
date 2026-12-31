import Foundation

/// What the server providers (WebDAV, S3) share: folder URLs, Keep Both
/// names, the missing Trash, and walking a folder up or down.
enum RemoteTransfers {
  /// Deeper folders than any real tree has; a server inventing folders
  /// without end (or a collection linked into itself) stops here.
  static let maxDownloadDepth = 32
  /// More items than a folder download anyone waits for.
  static let maxDownloadItems = 100_000

  /// The URL of a folder, with the trailing "/" servers need to tell it from a file.
  static func folderURL(_ url: URL) -> URL {
    url.hasDirectoryPath ? url : URL(string: url.absoluteString + "/") ?? url
  }

  /// `name` in `dir`, or "name 2", "name 3"… when `taken` (the folder's
  /// names) already holds it in any case: many servers do not tell
  /// `Report.pdf` from `report.pdf`, and on the others the two would clash
  /// as soon as they are downloaded to a Mac.
  static func uniqueURL(for name: String, in dir: URL, isDirectory: Bool, taken: Set<String>)
    -> URL
  {
    let folder = folderURL(dir)
    let wanted = folder.appendingPathComponent(name, isDirectory: isDirectory)
    let folded = Set(taken.map { FileNameKey.key($0, caseSensitive: false) })
    let chosen = KeepBothNamer.uniqueURL(for: wanted, in: folder, isDirectory: isDirectory) {
      folded.contains(FileNameKey.key($0.lastPathComponent, caseSensitive: false))
    }
    return folder.appendingPathComponent(chosen.lastPathComponent, isDirectory: isDirectory)
  }

  /// A server has no Trash: the pane asks about deleting permanently instead.
  static func refuseTrash(_ urls: [URL]) throws -> [TrashRecord] {
    guard let first = urls.first else { return [] }
    throw FileOperationError.noTrashOnVolume(first)
  }

  /// What a recursive download has seen so far: its depth, its item count and
  /// the folders it entered (a server-side link back up is a cycle).
  struct DownloadWalk {
    private(set) var depth = 0
    private(set) var items = 0
    private var entered: Set<String> = []
    /// Items that came down under a name of their own (`localNames`).
    private(set) var renamed: [RenamedItem] = []

    mutating func noteRenamed(_ item: RenamedItem) { renamed.append(item) }

    mutating func enter(_ folder: URL) throws {
      let key = folder.standardized.path
      guard entered.insert(key).inserted else {
        throw RemoteError.malformedResponse("folder \(key) contains itself")
      }
      depth += 1
      guard depth <= RemoteTransfers.maxDownloadDepth else {
        throw RemoteError.malformedResponse(
          "folders nested deeper than \(RemoteTransfers.maxDownloadDepth)")
      }
    }

    mutating func leave() { depth -= 1 }

    mutating func count() throws {
      items += 1
      guard items <= RemoteTransfers.maxDownloadItems else {
        throw RemoteError.tooLarge("more than \(RemoteTransfers.maxDownloadItems) items")
      }
    }
  }

  /// Downloads `url` to `local`: a file through `fetchFile`, a folder by
  /// listing it and downloading each item, within the walk's bounds. A name
  /// never writes outside its folder, whatever the server lists, and an
  /// item whose name is taken on a Mac by an earlier one comes down under a
  /// free name (`localNames`), noted in the walk. `fetchFile` returns
  /// whether the answer named the file's length and all of it came; without
  /// that the file is compared with the size listed, or the one
  /// `sizeOnServer` finds.
  static func download(
    _ url: URL, to local: URL, walk: inout DownloadWalk,
    list: (URL) async throws -> [FileItem],
    fetchFile: (_ remote: URL, _ local: URL) async throws -> Bool,
    sizeOnServer: (URL) async throws -> Int64?, listedSize: Int64? = nil
  ) async throws {
    guard url.hasDirectoryPath else {
      guard try await !fetchFile(url, local) else { return }
      var size = listedSize
      if size == nil { size = try await sizeOnServer(url) }
      if let size { try refuseCutShort(local, expected: size, name: url.lastPathComponent) }
      return
    }
    try walk.enter(url)
    defer { walk.leave() }
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    let inside = local.standardizedFileURL.path
    let items = try await list(url)
    for (item, name) in zip(items, localNames(for: items, in: local)) {
      try Task.checkCancellation()
      try walk.count()
      if let keptBy = name.keptBy {
        walk.noteRenamed(RenamedItem(original: item.name, local: name.name, keptBy: keptBy))
      }
      let child = local.appendingPathComponent(name.name, isDirectory: item.isDirectory)
      guard FSIdentity.path(child.standardizedFileURL.path, isInside: inside) else {
        throw RemoteError.malformedResponse(
          "“\(NameDirection.isolated(item.name))” leaves its folder")
      }
      try await download(
        item.url, to: child, walk: &walk, list: list, fetchFile: fetchFile,
        sizeOnServer: sizeOnServer, listedSize: item.size)
    }
  }

  /// A download with fewer bytes than the server has is no copy: the
  /// original may be deleted next, or the copy edited and sent back. More
  /// bytes are a file that grew meanwhile.
  static func refuseCutShort(_ file: URL, expected: Int64, name: String) throws {
    var status = stat()
    guard lstat(file.path, &status) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
    guard Int64(status.st_size) >= expected else {
      throw RemoteError.malformedResponse(
        "“\(NameDirection.isolated(name))” came down incomplete: "
          + "\(status.st_size) of \(expected) bytes")
    }
  }

  /// Checks a downloaded body against the length its answer named. False
  /// when it named none, or names the length of a packed form of the file.
  static func isWhole(_ file: URL, of response: HTTPURLResponse, name: String) throws -> Bool {
    let headers = response.lowercasedHeaders
    let encoding = headers["content-encoding"] ?? "identity"
    guard encoding.lowercased() == "identity",
      let expected = headers["content-length"].flatMap({ Int64($0) }), expected >= 0
    else { return false }
    try refuseCutShort(file, expected: expected, name: name)
    return true
  }

  /// A listed item's name in the local copy, and who kept its own name.
  struct LocalName: Equatable {
    let name: String
    let keptBy: String?
  }

  /// The name each listed item gets in `folder`, in listing order: its own,
  /// unless an earlier item already holds that name on a Mac (`Report.pdf`
  /// before `report.pdf`, `Straße` before `Strasse`). Then it gets the
  /// first Keep Both name that no listed item and no earlier choice holds,
  /// so a listed `Report 2.pdf` keeps its name too. Servers that tell such
  /// names apart are common (S3 keys are bytes, most file servers fold
  /// nothing); without this the second would replace the first on disk.
  static func localNames(for items: [FileItem], in folder: URL) -> [LocalName] {
    func key(_ name: String) -> String { FileNameKey.key(name, caseSensitive: false) }
    var taken = Set(items.map { key($0.name) })
    var holders: [String: String] = [:]
    var names: [LocalName] = []
    for item in items {
      guard let holder = holders[key(item.name)] else {
        holders[key(item.name)] = item.name
        names.append(LocalName(name: item.name, keptBy: nil))
        continue
      }
      let free = KeepBothNamer.uniqueURL(
        for: folder.appendingPathComponent(item.name), in: folder, isDirectory: item.isDirectory
      ) { taken.contains(key($0.lastPathComponent)) }.lastPathComponent
      taken.insert(key(free))
      names.append(LocalName(name: free, keptBy: holder))
    }
    return names
  }

  /// Uploads `local` to `target`: a folder is made with `makeFolder`, then
  /// its children follow; a file goes up with `putFile`; links are not
  /// followed. `advance` is called once per item. A pipe, a socket or a
  /// device is refused when it is the item to upload and passed over inside
  /// a folder, as a link is: read as a file it would hang the upload or
  /// arrive as an empty file.
  static func upload(
    _ local: URL, to target: URL,
    makeFolder: (URL) async throws -> Void,
    putFile: (_ local: URL, _ target: URL) async throws -> Void,
    advance: () -> Void
  ) async throws {
    guard !SpecialFile.isSpecial(local) else {
      throw SpecialFile.NotCopied(name: local.lastPathComponent)
    }
    try await uploadTree(
      local, to: target, makeFolder: makeFolder, putFile: putFile, advance: advance)
  }

  private static func uploadTree(
    _ local: URL, to target: URL,
    makeFolder: (URL) async throws -> Void,
    putFile: (_ local: URL, _ target: URL) async throws -> Void,
    advance: () -> Void
  ) async throws {
    let values = try local.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isSymbolicLink != true, !SpecialFile.isSpecial(local) else {
      advance()
      return
    }
    guard values.isDirectory == true else {
      try await putFile(local, target)
      advance()
      return
    }
    try await makeFolder(target)
    advance()
    let children = try FileManager.default.contentsOfDirectory(
      at: local, includingPropertiesForKeys: [.isDirectoryKey], options: [])
    for child in children {
      try Task.checkCancellation()
      let childIsDirectory =
        (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      try await uploadTree(
        child,
        to: target.appendingPathComponent(child.lastPathComponent, isDirectory: childIsDirectory),
        makeFolder: makeFolder, putFile: putFile, advance: advance)
    }
  }
}

extension HTTPURLResponse {
  /// Header fields keyed by lowercased name (HTTP names ignore case).
  var lowercasedHeaders: [String: String] {
    var headers: [String: String] = [:]
    for (name, value) in allHeaderFields {
      if let name = name as? String, let value = value as? String {
        headers[name.lowercased()] = value
      }
    }
    return headers
  }
}
