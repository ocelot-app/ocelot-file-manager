import Foundation

/// The walk: the regular files of the roots, and what could not be read.
extension DuplicateScanner {
  private static let keys: [URLResourceKey] = [
    .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
  ]
  private static let keySet = Set(keys)

  /// Regular files of every root, each inode once (hard links and roots that
  /// overlap are not duplicates of themselves). A network root is listed on
  /// GCD under watch: a share that stops answering mid-walk blocks its
  /// thread, not the scan, and Cancel works at once.
  static func list(
    roots: [URL], options: Options, isNetwork: (URL) -> Bool, tally: inout Tally,
    reporter: ProgressThrottle
  ) async throws -> [Candidate] {
    var listedFiles = Set<FileKey>()
    var candidates: [Candidate] = []
    for root in roots {
      let onNetwork = isNetwork(root)
      let seenBefore = tally.seen
      let listing: RootListing
      if onNetwork {
        listing = try await untilStalled(
          limit: stallLimit, atMost: longestListing, path: root.path
        ) { pulse in
          try listRoot(
            root, options: options, onNetwork: true, seenBefore: seenBefore, reporter: reporter,
            onItem: { _ in try pulse.beat() })
        }
      } else {
        listing = try listRoot(
          root, options: options, onNetwork: false, seenBefore: seenBefore, reporter: reporter,
          onItem: { seen in
            if seen.isMultiple(of: Cooperative.cancellationStride) {
              try Task.checkCancellation()
            }
          })
      }
      tally.seen += listing.seen
      tally.skipped += listing.skipped
      tally.unreadableFolders.formUnion(listing.unreadableFolders)
      tally.notDownloaded += listing.notDownloaded
      for candidate in listing.candidates where listedFiles.insert(candidate.file).inserted {
        candidates.append(candidate)
      }
    }
    return candidates
  }

  struct RootListing: Sendable {
    var candidates: [Candidate] = []
    var seen = 0
    var skipped = 0
    var unreadableFolders = Set<String>()
    var notDownloaded = 0
    /// Hard links within the root are one file.
    var seenFiles = Set<FileKey>()
  }

  /// One root's regular files, each file once (hard links within the root).
  /// What cannot be read is counted: the scan knows nothing about it.
  private static func listRoot(
    _ root: URL, options: Options, onNetwork: Bool, seenBefore: Int, reporter: ProgressThrottle,
    onItem: (Int) throws -> Void
  ) throws -> RootListing {
    var listing = RootListing()
    var enumerationOptions: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
    if !options.includeHidden { enumerationOptions.insert(.skipsHiddenFiles) }
    // A folder deleted during the walk holds nothing any more; a root that
    // is gone was asked for and not scanned.
    let start = DirectoryLoader.enumerable(root)
    var unreadable = Set<String>()
    guard
      let walker = FileManager.default.enumerator(
        at: start, includingPropertiesForKeys: keys, options: enumerationOptions,
        errorHandler: { url, error in
          let isRoot = url.standardizedFileURL == start.standardizedFileURL
          if isRoot || !isGone(error) { unreadable.insert(url.standardizedFileURL.path) }
          return true
        })
    else {
      listing.unreadableFolders = [root.path]
      return listing
    }
    for case let url as URL in walker {
      listing.seen += 1
      try onItem(listing.seen)
      reporter.report(.listing(filesSeen: seenBefore + listing.seen))
      note(url, options: options, onNetwork: onNetwork, in: &listing)
    }
    listing.unreadableFolders = unreadable
    return listing
  }

  /// Puts one item of the walk where it belongs: a file to compare, one that
  /// is not on this Mac, one that cannot be read, or nothing.
  private static func note(
    _ url: URL, options: Options, onNetwork: Bool, in listing: inout RootListing
  ) {
    let values: URLResourceValues
    do {
      values = try url.resourceValues(forKeys: keySet)
    } catch {
      if !isGone(error) { listing.skipped += 1 }
      return
    }
    guard values.isRegularFile == true, let size = values.fileSize.map(Int64.init),
      size >= options.minimumSize
    else { return }
    var status = stat()
    guard lstat(url.path, &status) == 0 else {
      if errno != ENOENT { listing.skipped += 1 }
      return
    }
    let file = FileKey(
      device: FSIdentity.Fingerprint.deviceNumber(status.st_dev), inode: UInt64(status.st_ino))
    guard listing.seenFiles.insert(file).inserted else { return }
    if status.st_flags & FileFlags.dataless.rawValue != 0 {
      listing.notDownloaded += 1
      return
    }
    listing.candidates.append(
      Candidate(
        url: url, size: size, modified: values.contentModificationDate, onNetwork: onNetwork,
        file: file))
  }

  /// The item is not there any more, as opposed to there and unreadable.
  static func isGone(_ error: Error) -> Bool {
    let error = error as NSError
    switch error.domain {
    case NSCocoaErrorDomain:
      return error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError
    case NSPOSIXErrorDomain:
      return error.code == Int(ENOENT)
    default:
      return false
    }
  }

  static func isDataless(_ url: URL) -> Bool {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return false }
    return info.st_flags & FileFlags.dataless.rawValue != 0
  }

  /// The size and date the listing saw: a file changed since is not reported.
  /// A fresh URL: the listing's URL caches the values it was enumerated
  /// with and would report the old size and date forever.
  static func stillAsListed(_ candidate: Candidate) -> Bool {
    let fresh = URL(fileURLWithPath: candidate.url.path)
    guard
      let values = try? fresh.resourceValues(forKeys: [
        .fileSizeKey, .contentModificationDateKey, .isRegularFileKey,
      ]),
      values.isRegularFile == true
    else { return false }
    return values.fileSize.map(Int64.init) == candidate.size
      && values.contentModificationDate == candidate.modified
  }
}
