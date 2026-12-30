import Foundation
import UniformTypeIdentifiers

/// Per-column values a listing reads only while their column is shown;
/// nil when not read or not available (archives, search hits).
public struct ItemDetails: Hashable, Sendable {
  public var posixMode: UInt16?
  public var owner: String?
  public var added: Date?
  public var accessed: Date?

  public init(
    posixMode: UInt16? = nil, owner: String? = nil, added: Date? = nil, accessed: Date? = nil
  ) {
    self.posixMode = posixMode
    self.owner = owner
    self.added = added
    self.accessed = accessed
  }
}

/// One entry of a directory listing. Plain data, provider-scoped identity
/// (`id == url.path`), safe to pass across concurrency boundaries.
public struct FileItem: Identifiable, Hashable, Sendable {
  public let id: String
  public let url: URL
  public let name: String
  public let isDirectory: Bool
  public let isPackage: Bool
  public let isSymlink: Bool
  public let isHidden: Bool
  /// `uchg` set: rename, move and deletion refuse it until unlocked.
  public let isLocked: Bool
  /// Values only some list columns show; read only while those are visible.
  public private(set) var details: ItemDetails
  /// The low 12 bits of `st_mode` (the item's own, a link's too); nil unless
  /// the Permissions column is shown.
  public var posixMode: UInt16? { details.posixMode }
  public private(set) var size: Int64?
  public let modified: Date?
  public let created: Date?
  /// Raw UTI identifier from the `contentType` resource value (e.g. "public.plain-text").
  public private(set) var contentTypeIdentifier: String?
  public private(set) var kindDescription: String
  public private(set) var tagNames: [String]
  /// Set for symbolic links and Finder aliases: what they point to.
  public private(set) var link: LinkInfo?

  /// Real folders on disk. Packages (`.app`, `.rtfd`) are leaves for the UI.
  /// Drops, merges, sizes and watchers rely on this meaning — never widen it.
  public var isNavigable: Bool { isDirectory && !isPackage }
  /// A zip/tar/7z/… file Ocelot can browse like a folder. Only one on a disk:
  /// the reader opens a path, so an archive on a server or inside another
  /// archive opens as a file, through a local copy.
  public var isArchive: Bool {
    url.isFileURL && !isDirectory && !isSymlink
      && ArchiveFormat.isSupportedArchive(name: name, contentTypeIdentifier: contentTypeIdentifier)
  }
  /// A link (symlink or alias) whose target is a real folder: entered like one,
  /// sorted with folders, a drop target. `isNavigable` stays false for it.
  public var isLinkToFolder: Bool { link?.target == .folder }
  /// A link whose target is an archive Ocelot can browse.
  public var isLinkToArchive: Bool {
    guard url.isFileURL, let link, link.target == .file,
      let name = link.targetURL?.lastPathComponent
    else {
      return false
    }
    return ArchiveFormat.isSupportedArchive(
      name: name, contentTypeIdentifier: link.targetContentType)
  }
  public var isBrokenLink: Bool { link?.isBroken ?? false }
  /// Folders-first puts these on top: real folders and links to folders (a link
  /// sorts as what it leads to).
  public var sortsAsFolder: Bool { isNavigable || isLinkToFolder }
  /// Double-click, Enter, Up and the tree use this: folders, archives and links to either.
  public var canEnter: Bool { isNavigable || isArchive || isLinkToFolder || isLinkToArchive }

  public init(
    url: URL,
    name: String? = nil,
    isDirectory: Bool,
    isPackage: Bool = false,
    isSymlink: Bool = false,
    isHidden: Bool = false,
    isLocked: Bool = false,
    details: ItemDetails = ItemDetails(),
    size: Int64? = nil,
    modified: Date? = nil,
    created: Date? = nil,
    contentTypeIdentifier: String? = nil,
    kindDescription: String? = nil,
    tagNames: [String] = [],
    link: LinkInfo? = nil
  ) {
    self.id = url.path
    self.url = url
    self.name =
      name ?? (ArchiveURL.isArchiveURL(url) ? ArchiveURL.name(of: url) : url.lastPathComponent)
    self.isDirectory = isDirectory
    self.isPackage = isPackage
    self.isSymlink = isSymlink
    self.isHidden = isHidden
    self.isLocked = isLocked
    self.details = details
    self.size = size
    self.modified = modified
    self.created = created
    self.contentTypeIdentifier = contentTypeIdentifier
    self.kindDescription =
      kindDescription
      ?? FileItem.kindDescription(
        forType: contentTypeIdentifier,
        isDirectory: isDirectory, isPackage: isPackage)
    self.tagNames = tagNames
    self.link = link
  }

  /// Builds an item from batched resource values (see `DirectoryLoader.resourceKeys`).
  public init(url: URL, values: URLResourceValues) {
    let isDir = values.isDirectory ?? false
    let isPkg = values.isPackage ?? false
    let name = url.lastPathComponent
    let hidden = (values.isHidden ?? false) || name.hasPrefix(".")
    self.init(
      url: url,
      name: name,
      isDirectory: isDir,
      isPackage: isPkg,
      isSymlink: values.isSymbolicLink ?? false,
      isHidden: hidden,
      isLocked: values.isUserImmutable ?? false,
      size: values.fileSize.map { Int64($0) },
      modified: values.contentModificationDate,
      created: values.creationDate,
      contentTypeIdentifier: values.contentType?.identifier,
      kindDescription: nil,
      tagNames: values.tagNames ?? []
    )
  }

  /// Same item with the values its visible columns need.
  public func withDetails(_ details: ItemDetails) -> FileItem {
    var item = self
    item.details = details
    return item
  }

  /// Same item under another path, after a rename.
  public func renamed(to url: URL) -> FileItem {
    FileItem(
      url: url, isDirectory: isDirectory, isPackage: isPackage, isSymlink: isSymlink,
      isHidden: isHidden, isLocked: isLocked, details: details, size: size, modified: modified,
      created: created, contentTypeIdentifier: contentTypeIdentifier,
      kindDescription: kindDescription, tagNames: tagNames, link: link)
  }

  /// Same item with a corrected content type (and the Kind that follows from it):
  /// a `.ts` that turned out to be TypeScript, not a video (ContentSniffer).
  public func withContentType(_ identifier: String) -> FileItem {
    var item = self
    item.contentTypeIdentifier = identifier
    item.kindDescription = FileItem.kindDescription(
      forType: identifier, isDirectory: isDirectory, isPackage: isPackage)
    return item
  }

  /// Same item with different tags (tags are backfilled lazily for big folders).
  public func withTags(_ tags: [String]) -> FileItem {
    var item = self
    item.tagNames = tags
    return item
  }

  /// The same item described as a link: Kind and Size tell what the TARGET is
  /// (a link is shown as what it leads to), the type is the target's so
  /// kind filters and plugins see "image" for a link to an image.
  public func withLink(_ info: LinkInfo) -> FileItem {
    let kind: String
    switch info.target {
    case .folder: kind = FileItem.kindDescription(forType: nil, isDirectory: true, isPackage: false)
    case .package, .file:
      kind = FileItem.kindDescription(
        forType: info.targetContentType, isDirectory: false, isPackage: false)
    case .missing, .cycle: kind = FileItem.brokenLinkKind
    case .unreachable, .remote, .notConnected:
      kind = info.kind == .alias ? FileItem.aliasKind : FileItem.linkKind
    }
    var item = self
    item.size = info.targetSize
    item.contentTypeIdentifier = info.targetContentType ?? contentTypeIdentifier
    item.kindDescription = kind
    item.link = info
    return item
  }

  private static let brokenLinkKind = String(localized: "Broken link")
  private static let linkKind = String(localized: "Symbolic link")
  private static let aliasKind = String(localized: "Alias")

  /// The Kind string, as the system describes the type. Uses UTType's localized description when the
  /// system knows the type, otherwise a generic fallback. Memoized per UTI:
  /// the LaunchServices lookup costs ~40 µs and a 30k listing would do it 30k times.
  public static func kindDescription(
    forType identifier: String?,
    isDirectory: Bool,
    isPackage: Bool
  ) -> String {
    // Plain folders are always "Folder": the system string for public.folder is
    // lowercase ("folder") and the Kind column capitalizes it.
    if isDirectory && !isPackage { return folderKind }
    guard let identifier else { return documentKind }
    return KindCache.shared.description(for: identifier)
  }

  private static let folderKind = String(localized: "Folder")
  private static let documentKind = String(localized: "Document")

  private final class KindCache: @unchecked Sendable {
    static let shared = KindCache()
    /// Guards `cache`: kinds are described from every listing thread at once.
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    func description(for identifier: String) -> String {
      lock.lock()
      if let hit = cache[identifier] {
        lock.unlock()
        return hit
      }
      lock.unlock()
      let value: String
      if let type = UTType(identifier), let description = type.localizedDescription,
        !description.isEmpty
      {
        value = description
      } else {
        value = FileItem.documentKind
      }
      lock.lock()
      cache[identifier] = value
      lock.unlock()
      return value
    }
  }
}

extension Array where Element == FileItem {
  /// The items with each id once, the first occurrence kept, order unchanged.
  /// Ids must be unique in a listing: panes index items by id and SwiftUI
  /// lists identify rows by it, so a repeated id corrupts both. Listings come
  /// from disks, archives, servers and plugins; none is trusted to repeat nothing.
  public func uniquedByID() -> [FileItem] {
    var seen = Set<String>()
    seen.reserveCapacity(count)
    return filter { seen.insert($0.id).inserted }
  }
}
