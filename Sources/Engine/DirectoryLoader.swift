import Foundation

/// What a listing reads besides the basic resource values: only what a
/// visible column needs, so the 30k-entry budget is not spent on
/// columns nobody shows.
public struct ListingOptions: Sendable, Equatable {
  /// `st_mode` per entry, for the Permissions column.
  public var includeModes: Bool
  /// The owner's account name, for the Owner column.
  public var includeOwners: Bool
  /// When the item arrived in its folder, for the Date Added column.
  public var includeAddedDates: Bool
  /// When the content was last read, for the Date Accessed column.
  public var includeAccessDates: Bool

  public init(
    includeModes: Bool = false, includeOwners: Bool = false,
    includeAddedDates: Bool = false, includeAccessDates: Bool = false
  ) {
    self.includeModes = includeModes
    self.includeOwners = includeOwners
    self.includeAddedDates = includeAddedDates
    self.includeAccessDates = includeAccessDates
  }

  /// The dates join the bulk prefetch: one batched call, not one per entry.
  var extraResourceKeys: [URLResourceKey] {
    var keys: [URLResourceKey] = []
    if includeAddedDates { keys.append(.addedToDirectoryDateKey) }
    if includeAccessDates { keys.append(.contentAccessDateKey) }
    return keys
  }

  /// Mode and owner come from one `lstat` per entry.
  var needsStat: Bool { includeModes || includeOwners }
}

/// Lists a directory with one batched resource-value fetch per entry.
/// Pure Foundation; runs off the main actor because it is a nonisolated
/// async function (callers `await` it).
public struct DirectoryLoader: Sendable {
  public static let resourceKeys: [URLResourceKey] = [
    .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
    .fileSizeKey, .contentModificationDateKey, .creationDateKey,
    .contentTypeKey, .tagNamesKey, .isAliasFileKey, .isUserImmutableKey,
  ]

  /// Same set minus tags: search must not fetch tagNames for every candidate
  /// (the tags filter reads them only for the items it checks).
  public static let searchResourceKeys: [URLResourceKey] = resourceKeys.filter {
    $0 != .tagNamesKey
  }

  public init() {}

  /// Folders with more entries than this skip the per-item tag read (one
  /// `getxattr` syscall each — 30k of them cost ~1 s); tags arrive later via
  /// `taggedItems(in:)`.
  public static let inlineTagsLimit = 2_000

  public struct Listing: Sendable {
    public let items: [FileItem]
    /// True when tagNames were NOT fetched (big folder) — caller may backfill.
    public let tagsDeferred: Bool
  }

  public func listing(_ url: URL, includeHidden: Bool, options: ListingOptions = ListingOptions())
    async throws -> Listing
  {
    try Self.listingSync(url, includeHidden: includeHidden, options: options)
  }

  /// Synchronous core, exposed for tests and for callers that already run on
  /// a background executor. Never call from the main thread in app code.
  public static func loadSync(_ url: URL, includeHidden: Bool) throws -> [FileItem] {
    try listingSync(url, includeHidden: includeHidden).items
  }

  public static func listingSync(
    _ url: URL, includeHidden: Bool, options: ListingOptions = ListingOptions()
  ) throws -> Listing {
    // Measured on 30k files: prefetching tagNames here costs ~640 ms (one getxattr per
    // entry inside the bulk call); prefetching the rest costs ~150 ms. So tags are
    // never part of the bulk prefetch — small folders read them per item afterwards.
    let keys = searchResourceKeys + options.extraResourceKeys
    let folder = url.standardizedFileURL.path
    let mountsHere = ProtectedFolders.networkMountNames(
      in: folder, mountPoints: MountTable.shared.networkMountPoints)
    let urls = try entries(of: url, keys: keys, avoiding: mountsHere)
    let deferTags = urls.count > inlineTagsLimit
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    var items: [FileItem] = []
    items.reserveCapacity(urls.count)
    let keySet = Set(keys)
    let tagKey: Set<URLResourceKey> = [.tagNamesKey]
    for entry in urls {
      if mountsHere.contains(entry.lastPathComponent) {
        // Shown as a folder without asking the volume anything (see `entries`).
        let shown = url.appendingPathComponent(entry.lastPathComponent, isDirectory: true)
        items.append(FileItem(url: shown, isDirectory: true))
        continue
      }
      // A disappearing entry mid-listing is routine: skip it, do not fail the load.
      guard let values = try? entry.resourceValues(forKeys: keySet) else { continue }
      // FileManager hands back canonical URLs (/private/tmp/x for /tmp). Items keep the
      // path the pane shows, so `FileItem.id` matches what the UI selects by path.
      let shown = url.appendingPathComponent(
        entry.lastPathComponent, isDirectory: values.isDirectory ?? false)
      var item = Self.item(shown, values: values)
      if !includeHidden && item.isHidden { continue }
      if !deferTags,
        ProtectedFolders.readsTags(
          of: entry.lastPathComponent, in: folder, home: home),
        let tags = (try? entry.resourceValues(forKeys: tagKey))?.tagNames, !tags.isEmpty
      {
        item = item.withTags(tags)
      }
      if options != ListingOptions() {
        item = item.withDetails(Self.details(of: entry.path, values: values, options: options))
      }
      if !item.isDirectory,
        let corrected = ContentSniffer.correctedType(
          for: entry, systemType: item.contentTypeIdentifier)
      {
        item = item.withContentType(corrected)
      }
      items.append(item)
    }
    // iCloud Drive shows the apps' documents folders beside the user's files; the listing adds them.
    if CloudDrive.isDrive(url), CloudDrive.listsAppFolders {
      items += CloudDrive.appFolders(includeHidden: includeHidden)
    }
    return Listing(items: items, tagsDeferred: deferTags)
  }

  /// The folder's entries. The batched fetch asks every entry for its
  /// attributes, a mounted network volume included, and macOS answers that
  /// with a privacy question before the user opened the volume. So a folder
  /// holding such a mount point is read by name and each other entry asks
  /// for its own values in the loop.
  static func entries(of url: URL, keys: [URLResourceKey], avoiding mountNames: Set<String>)
    throws -> [URL]
  {
    let folder = enumerable(url)
    guard !mountNames.isEmpty else {
      return try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: keys, options: [])
    }
    return try FileManager.default.contentsOfDirectory(atPath: folder.path).map {
      folder.appendingPathComponent($0)
    }
  }

  /// What the visible columns need beyond the basics. `lstat`, so a link
  /// reports its own mode and owner; one cheap syscall per entry, paid only
  /// while a column shows them. An unknown account shows its numeric id.
  static func details(of path: String, values: URLResourceValues, options: ListingOptions)
    -> ItemDetails
  {
    var details = ItemDetails()
    if options.includeAddedDates { details.added = values.addedToDirectoryDate }
    if options.includeAccessDates { details.accessed = values.contentAccessDate }
    guard options.needsStat else { return details }
    var info = stat()
    guard lstat(path, &info) == 0 else { return details }
    if options.includeModes { details.posixMode = UInt16(info.st_mode & 0o7777) }
    if options.includeOwners {
      details.owner = PrincipalNames.user(info.st_uid) ?? String(info.st_uid)
    }
    return details
  }

  /// `contentsOfDirectory` refuses a path whose LAST component is a symbolic
  /// link (ENOTDIR — it opens with O_NOFOLLOW), even for `/tmp`. Such a folder
  /// is enumerated at its resolved location while items keep the path the
  /// pane shows (a link is entered at the link's path).
  static func enumerable(_ url: URL) -> URL {
    guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true else {
      return url
    }
    return url.resolvingSymlinksInPath()
  }

  /// An entry as an item; symbolic links and Finder aliases also get their
  /// target. Only link entries pay for the extra lookups.
  public static func item(_ url: URL, values: URLResourceValues) -> FileItem {
    let item = FileItem(url: url, values: values)
    if values.isSymbolicLink == true { return item.withLink(LinkResolver.resolveSymlink(at: url)) }
    // `isAliasFile` is also true for symlinks, hence the order.
    if values.isAliasFile == true {
      return item.withLink(LinkResolver.readAlias(at: url, fileSize: values.fileSize))
    }
    return item
  }

  /// Backfill for deferred tags: returns only items that actually carry tags.
  public static func taggedItems(in items: [FileItem]) throws -> [FileItem] {
    var tagged: [FileItem] = []
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    for (index, item) in items.enumerated() {
      if index.isMultiple(of: Cooperative.cancellationStride) { try Task.checkCancellation() }
      let folder = item.url.deletingLastPathComponent().standardizedFileURL.path
      guard
        ProtectedFolders.readsTags(of: item.name, in: folder, home: home),
        let tags = (try? item.url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames,
        !tags.isEmpty
      else { continue }
      tagged.append(item.withTags(tags))
    }
    return tagged
  }
}
