import Foundation

/// Errors shared by every provider. Plain enum so it crosses plugin transports as data.
public enum FileSystemError: Error, Equatable, Sendable {
  /// The provider cannot do this at all (e.g. read-only VFS).
  case unsupported(String)
  case noProvider(scheme: String)
  /// No answer within the budget (NetworkIO, BoundedWait). It may be a server
  /// or a disk of this Mac: the text names neither, a caller that knows does.
  case timedOut(path: String)
  /// A protected zip entry: the UI asks for the password and retries.
  case passwordRequired(path: String)
  /// Encrypted 7z / rar: detected, not supported.
  case encryptedUnsupported(path: String)
}

extension FileSystemError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .unsupported(let reason): return reason
    case .noProvider(let scheme):
      return String(localized: "No provider for “\(NameDirection.isolated(scheme))” locations.")
    case .timedOut: return String(localized: "There was no answer in time.")
    case .passwordRequired(let path):
      return String(
        localized:
          "“\(NameDirection.isolated((path as NSString).lastPathComponent))” needs a password.")
    case .encryptedUnsupported(let path):
      return String(
        localized:
          "“\(NameDirection.isolated((path as NSString).lastPathComponent))” is encrypted; Ocelot cannot open encrypted 7z or RAR archives."
      )
    }
  }
}

/// VFS seam resolved by URL scheme. Panes and the OperationEngine go through this —
/// never through FileManager directly, so every scheme behaves the same way.
public protocol FileSystemProvider: Sendable {
  var scheme: String { get }
  func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem]
  /// Listing plus the "tags deferred" flag; default implementation wraps `list`.
  func listing(_ directory: URL, includeHidden: Bool) async throws -> DirectoryLoader.Listing
  /// The same with extra per-entry data for visible columns; providers that
  /// cannot supply it ignore `options` (the default does).
  func listing(_ directory: URL, includeHidden: Bool, options: ListingOptions) async throws
    -> DirectoryLoader.Listing
  func rename(_ url: URL, to name: String) async throws -> URL
  func trash(_ urls: [URL]) async throws -> [TrashRecord]
  func deletePermanently(_ urls: [URL]) async throws
  func createFolder(in dir: URL, name: String) async throws -> URL
  /// A new file with `contents`, KeepBoth-numbered (New Document).
  func createFile(in dir: URL, name: String, contents: Data) async throws -> URL
  func copy(_ sources: [URL], into dir: URL) async throws -> [URL]
  func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord]
  /// A real file on disk for `url` (Quick Look, Open, Copy, drag need one).
  /// The local provider returns the URL itself; non-local providers extract or download.
  func localCopy(_ url: URL) async throws -> LocalCopy
  /// A server on the network: listings poll instead of watching,
  /// and a slow answer shows "waiting for the server".
  var isRemote: Bool { get }
  /// Copies a local file or folder onto the provider's storage, under its own
  /// name, KeepBoth-numbered on a clash; `progress` reports (done, total)
  /// files. Returns where it landed.
  func upload(_ local: URL, into dir: URL, progress: @escaping @Sendable (Int, Int) -> Void)
    async throws -> URL
  /// Whether `url` can be written to (and, when known, the space left).
  func directoryStats(_ url: URL) async throws -> FSAccess.DirectoryStats
  /// The top folder the user can reach on a server (a saved WebDAV server
  /// starts at its base path, not at the host's root).
  func isRoot(_ url: URL) -> Bool
  /// Whether the items of `folder` can be renamed and deleted at all: a
  /// storage server's buckets are made and removed in its own console.
  func changesItems(in folder: URL) -> Bool
  /// A token that changes when the folder's entries change (an ETag, a date),
  /// fetched with one small request; nil when the location has none — the
  /// caller then reads the listing.
  func folderStamp(_ url: URL) async -> String?
}

extension FileSystemProvider {
  public func listing(_ directory: URL, includeHidden: Bool) async throws -> DirectoryLoader.Listing
  {
    DirectoryLoader.Listing(
      items: try await list(directory, includeHidden: includeHidden), tagsDeferred: false)
  }

  public func localCopy(_ url: URL) async throws -> LocalCopy { LocalCopy(url: url) }

  public var isRemote: Bool { false }

  public func changesItems(in folder: URL) -> Bool { true }

  public func upload(_ local: URL, into dir: URL, progress: @escaping @Sendable (Int, Int) -> Void)
    async throws -> URL
  {
    throw FileSystemError.unsupported(
      String(localized: "Files cannot be copied to “\(NameDirection.isolated(scheme))” locations."))
  }

  public func directoryStats(_ url: URL) async throws -> FSAccess.DirectoryStats {
    FSAccess.DirectoryStats()
  }

  public func isRoot(_ url: URL) -> Bool { RemoteURL.isRoot(url) }

  public func folderStamp(_ url: URL) async -> String? { nil }

  /// Providers that cannot write files say so; the pane shows the usual alert.
  public func createFile(in dir: URL, name: String, contents: Data) async throws -> URL {
    throw CocoaError(.featureUnsupported)
  }

  public func listing(_ directory: URL, includeHidden: Bool, options: ListingOptions) async throws
    -> DirectoryLoader.Listing
  {
    try await listing(directory, includeHidden: includeHidden)
  }
}

/// The `file` scheme. Listing delegates to DirectoryLoader, mutations to
/// FileOperations (simple copy/move; transfers with clashes go through OperationEngine).
public struct LocalFileSystemProvider: FileSystemProvider {
  public let scheme = "file"
  private let loader = DirectoryLoader()
  private let operations = FileOperations()

  public init() {}

  public func list(_ directory: URL, includeHidden: Bool) async throws -> [FileItem] {
    try await listing(directory, includeHidden: includeHidden).items
  }

  /// Network folders are listed on NetworkIO's queue with a timeout:
  /// a dead SMB share must neither hang the UI nor exhaust the cooperative pool.
  /// A local link that leads onto a share counts as network too.
  public func listing(_ directory: URL, includeHidden: Bool) async throws -> DirectoryLoader.Listing
  {
    try await listing(directory, includeHidden: includeHidden, options: ListingOptions())
  }

  public func listing(_ directory: URL, includeHidden: Bool, options: ListingOptions) async throws
    -> DirectoryLoader.Listing
  {
    if MountTable.shared.isNetworkResolvingLinks(directory) {
      return try await NetworkIO.run(timeout: NetworkIO.listingTimeout, path: directory.path) {
        try DirectoryLoader.listingSync(directory, includeHidden: includeHidden, options: options)
      }
    }
    return try await loader.listing(directory, includeHidden: includeHidden, options: options)
  }

  public func rename(_ url: URL, to name: String) async throws -> URL {
    try operations.rename(url, to: name)
  }

  public func trash(_ urls: [URL]) async throws -> [TrashRecord] {
    try operations.trash(urls)
  }

  public func deletePermanently(_ urls: [URL]) async throws {
    try operations.deletePermanently(urls)
  }

  public func createFolder(in dir: URL, name: String) async throws -> URL {
    try operations.createFolder(in: dir, name: name)
  }

  public func createFile(in dir: URL, name: String, contents: Data) async throws -> URL {
    try operations.createFile(in: dir, name: name, contents: contents)
  }

  public func copy(_ sources: [URL], into dir: URL) async throws -> [URL] {
    try operations.copy(sources, into: dir)
  }

  public func move(_ sources: [URL], into dir: URL) async throws -> [MoveRecord] {
    try operations.move(sources, into: dir)
  }
}

/// A real file on disk for a provider's item, and what in it came down
/// under another name than the provider's.
public struct LocalCopy: Sendable, Equatable {
  public let url: URL
  public let renamed: [RenamedItem]
  /// What the item holds in its archive and the copy does not.
  public let leftOut: LeftOutItems

  public init(url: URL, renamed: [RenamedItem] = [], leftOut: LeftOutItems = LeftOutItems()) {
    self.url = url
    self.renamed = renamed
    self.leftOut = leftOut
  }
}

/// An item a server keeps apart from its neighbour although on a Mac the
/// two names are one (`report.pdf` beside `Report.pdf`): the neighbour kept
/// the name, this one got a free one (`report 2.pdf`) in the copy.
public struct RenamedItem: Sendable, Equatable {
  public let original: String
  public let local: String
  public let keptBy: String

  public init(original: String, local: String, keptBy: String) {
    self.original = original
    self.local = local
    self.keptBy = keptBy
  }
}
