import CommonCrypto
import Foundation

/// One file of a duplicate group, as it was when the scan saw it.
public struct DuplicateFile: Sendable, Equatable, Hashable {
  public let url: URL
  public let modified: Date?
  public init(url: URL, modified: Date?) {
    self.url = url
    self.modified = modified
  }
}

/// Files with identical content (same size, same SHA-256).
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
  /// The content hash: stable for the same content, unique per group.
  public let id: String
  public let size: Int64
  /// Sorted by path; at least two.
  public let files: [DuplicateFile]

  public init(id: String, size: Int64, files: [DuplicateFile]) {
    self.id = id
    self.size = size
    self.files = files
  }

  /// What deleting all but one copy would free.
  public var wastedBytes: Int64 {
    size.multipliedReportingOverflow(by: Int64(files.count - 1)).partialValue
  }

  /// Which copy to keep when the user picks a rule.
  public enum KeepRule: String, CaseIterable, Sendable {
    case newest, oldest, shortestPath
  }

  /// The copy `rule` keeps; ties go to the path that sorts first (`max`
  /// and `min` keep the first of equal elements). Nil only for an empty group.
  public func kept(by rule: KeepRule) -> DuplicateFile? {
    let ordered = files.sorted {
      $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
    }
    switch rule {
    case .newest:
      return ordered.max { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
    case .oldest:
      return ordered.min { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) }
    case .shortestPath:
      return ordered.min { $0.url.path.count < $1.url.path.count }
    }
  }

  /// Every copy but the one `rule` keeps: never the whole group.
  public func removals(by rule: KeepRule) -> [URL] {
    guard let keep = kept(by: rule)?.url else { return [] }
    return files.map(\.url).filter { $0 != keep }
  }
}

/// What a scan found, and what it had to leave out.
public struct DuplicateScanResult: Sendable, Equatable {
  /// Largest waste first.
  public let groups: [DuplicateGroup]
  public let filesSeen: Int
  /// Vanished, unreadable, changed during the scan, or timed out on a network volume.
  public let skipped: Int
  /// Cloud files not on this Mac (iCloud, File Provider): never downloaded to be hashed.
  public let notDownloaded: Int

  public var wastedBytes: Int64 { groups.reduce(0) { $0 &+ $1.wastedBytes } }
}

/// Where a scan is, for the status bar.
public enum DuplicateScanProgress: Sendable, Equatable {
  case listing(filesSeen: Int)
  case hashing(done: Int, total: Int)
}

/// Finds files with identical content under one or more roots.
/// Staged so big trees stay cheap: files are grouped by size, then by a hash
/// of their first 64 KB, and only files still tied are hashed in full.
/// Walks never descend symbolic links or packages; hard links to one file
/// count once; cloud placeholders are skipped, never downloaded.
/// Blocking and long: call from a detached task; cancellable.
public enum DuplicateScanner {
  /// Hashing the start first rules out most same-size files after one read.
  public static let prefixBytes = 64 * 1_024
  /// Files are read in slices this size: never whole into memory.
  public static let readSlice = 1_024 * 1_024
  /// Progress is reported at most this often.
  static let progressInterval: TimeInterval = 0.1
  /// A file on a network volume that takes longer than this to hash is skipped.
  public static let networkFileTimeout: Duration = .seconds(60)
  public struct Options: Sendable {
    public var includeHidden = false
    /// Smaller files are not compared (empty files are not duplicates in any useful sense).
    public var minimumSize: Int64 = 1
    public init(includeHidden: Bool = false, minimumSize: Int64 = 1) {
      self.includeHidden = includeHidden
      self.minimumSize = minimumSize
    }
  }

  struct Candidate: Sendable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let onNetwork: Bool
    let file: FileKey
  }

  /// The file itself, whatever path reached it: a root that is a link to
  /// another root, or two roots that overlap, list one file under two paths,
  /// and a file is never a duplicate of itself (trashing "one copy" would
  /// trash the only one). Hard links are one file too.
  struct FileKey: Sendable, Hashable {
    let device: UInt64
    let inode: UInt64
  }

  public static func scan(
    roots: [URL], options: Options = Options(), isNetwork: @Sendable (URL) -> Bool = { _ in false },
    progress: @escaping @Sendable (DuplicateScanProgress) -> Void = { _ in }
  ) async throws -> DuplicateScanResult {
    var tally = Tally()
    let reporter = ProgressThrottle(report: progress)
    let candidates = try await list(
      roots: roots, options: options, isNetwork: isNetwork, tally: &tally, reporter: reporter)
    let bySize = Dictionary(grouping: candidates, by: \.size).values.filter { $0.count > 1 }
    let total = bySize.reduce(0) { $0 + $1.count }
    var hashed = 0
    var groups: [DuplicateGroup] = []
    for sameSize in bySize {
      try Task.checkCancellation()
      groups += try await contentGroups(
        of: sameSize, tally: &tally, hashed: &hashed, total: total, reporter: reporter)
    }
    groups.sort {
      $0.wastedBytes != $1.wastedBytes ? $0.wastedBytes > $1.wastedBytes : $0.id < $1.id
    }
    return DuplicateScanResult(
      groups: groups, filesSeen: tally.seen, skipped: tally.skipped,
      notDownloaded: tally.notDownloaded)
  }

  /// Files of one size: hashed by their first bytes, then (when longer) whole;
  /// a group is kept when at least two of its files are still as listed.
  private static func contentGroups(
    of sameSize: [Candidate], tally: inout Tally, hashed: inout Int, total: Int,
    reporter: ProgressThrottle
  ) async throws -> [DuplicateGroup] {
    let size = sameSize[0].size
    let byPrefix = try await group(
      sameSize, bytes: min(Int64(prefixBytes), size), tally: &tally, done: &hashed,
      total: total, reporter: reporter)
    var groups: [DuplicateGroup] = []
    for tied in byPrefix where tied.value.count > 1 {
      // A file no longer than the prefix was hashed whole already.
      let byContent =
        size <= Int64(prefixBytes)
        ? [tied.key: tied.value]
        : try await group(
          tied.value, bytes: size, tally: &tally, done: &hashed, total: total, reporter: reporter,
          counts: false)
      for (hash, files) in byContent where files.count > 1 {
        let unchanged = files.filter { stillAsListed($0) }
        tally.skipped += files.count - unchanged.count
        guard unchanged.count > 1 else { continue }
        let sorted = unchanged.sorted {
          $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
        groups.append(
          DuplicateGroup(
            id: hash, size: size,
            files: sorted.map { DuplicateFile(url: $0.url, modified: $0.modified) }))
      }
    }
    return groups
  }

  struct Tally {
    var seen = 0
    var skipped = 0
    var notDownloaded = 0
  }

  // MARK: Listing

  private static let keys: [URLResourceKey] = [
    .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
  ]
  private static let keySet = Set(keys)

  /// Regular files of every root, each inode once (hard links and roots that
  /// overlap are not duplicates of themselves). A network root is listed on
  /// GCD under a deadline: a share that stops answering mid-walk blocks its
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
        let stop = FolderSizer.StopFlag()
        listing = try await withTaskCancellationHandler {
          try await NetworkIO.run(timeout: networkListingTimeout, path: root.path) {
            try listRoot(
              root, options: options, onNetwork: true, seenBefore: seenBefore, reporter: reporter,
              isCancelled: { stop.isStopped })
          }
        } onCancel: {
          stop.stop()
        }
      } else {
        listing = try listRoot(
          root, options: options, onNetwork: false, seenBefore: seenBefore, reporter: reporter,
          isCancelled: { Task.isCancelled })
      }
      tally.seen += listing.seen
      tally.notDownloaded += listing.notDownloaded
      for candidate in listing.candidates where listedFiles.insert(candidate.file).inserted {
        candidates.append(candidate)
      }
    }
    return candidates
  }

  /// A walk of a network share may legitimately take minutes; past this it
  /// is taken for a share that stopped answering.
  static let networkListingTimeout: Duration = .seconds(600)

  struct RootListing: Sendable {
    var candidates: [Candidate] = []
    var seen = 0
    var notDownloaded = 0
  }

  /// One root's regular files, each file once (hard links within the root).
  private static func listRoot(
    _ root: URL, options: Options, onNetwork: Bool, seenBefore: Int, reporter: ProgressThrottle,
    isCancelled: () -> Bool
  ) throws -> RootListing {
    var listing = RootListing()
    var seenFiles = Set<FileKey>()
    var enumerationOptions: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
    if !options.includeHidden { enumerationOptions.insert(.skipsHiddenFiles) }
    guard
      let walker = FileManager.default.enumerator(
        at: DirectoryLoader.enumerable(root), includingPropertiesForKeys: keys,
        options: enumerationOptions, errorHandler: { _, _ in true })
    else { return listing }
    for case let url as URL in walker {
      listing.seen += 1
      if listing.seen.isMultiple(of: Cooperative.cancellationStride), isCancelled() {
        throw CancellationError()
      }
      reporter.report(.listing(filesSeen: seenBefore + listing.seen))
      guard let values = try? url.resourceValues(forKeys: keySet), values.isRegularFile == true,
        let size = values.fileSize.map(Int64.init), size >= options.minimumSize
      else { continue }
      var status = stat()
      guard lstat(url.path, &status) == 0 else { continue }  // gone since it was listed
      let file = FileKey(
        device: FSIdentity.Fingerprint.deviceNumber(status.st_dev), inode: UInt64(status.st_ino))
      guard seenFiles.insert(file).inserted else { continue }
      if status.st_flags & FileFlags.dataless.rawValue != 0 {
        listing.notDownloaded += 1
        continue
      }
      listing.candidates.append(
        Candidate(
          url: url, size: size, modified: values.contentModificationDate, onNetwork: onNetwork,
          file: file))
    }
    return listing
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

  // MARK: Hashing

  /// Groups `files` by the SHA-256 of their first `bytes` bytes; unreadable
  /// files are counted and left out.
  private static func group(
    _ files: [Candidate], bytes: Int64, tally: inout Tally, done: inout Int, total: Int,
    reporter: ProgressThrottle, counts: Bool = true
  ) async throws -> [String: [Candidate]] {
    var result: [String: [Candidate]] = [:]
    for file in files {
      try Task.checkCancellation()
      if counts {
        done += 1
        reporter.report(.hashing(done: done, total: total))
      }
      guard let hash = await hash(file, bytes: bytes) else {
        tally.skipped += 1
        continue
      }
      result[hash, default: []].append(file)
    }
    return result
  }

  private static func hash(_ file: Candidate, bytes: Int64) async -> String? {
    let url = file.url
    guard file.onNetwork else { return try? sha256(of: url, bytes: bytes) }
    return try? await NetworkIO.run(timeout: networkFileTimeout, path: url.path) {
      try sha256(of: url, bytes: bytes)
    }
  }

  /// SHA-256 of the first `bytes` bytes, read in slices. Opened without
  /// following a link and checked to be a regular file AFTER opening: a file
  /// swapped for a link or a FIFO since the listing is refused, never read.
  static func sha256(of url: URL, bytes: Int64) throws -> String {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
      throw POSIXError(.EFTYPE)
    }
    var context = CC_SHA256_CTX()
    CC_SHA256_Init(&context)
    var remaining = bytes
    while remaining > 0 {
      try Task.checkCancellation()
      guard let chunk = try handle.read(upToCount: Int(min(Int64(readSlice), remaining))),
        !chunk.isEmpty
      else { break }
      chunk.withUnsafeBytes { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
      remaining -= Int64(chunk.count)
    }
    guard remaining == 0 else { throw POSIXError(.EIO) }  // shorter than listed: it changed
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&digest, &context)
    return Hex.lowercase(digest)
  }

}

/// Reports progress at most every `DuplicateScanner.progressInterval`.
final class ProgressThrottle: @unchecked Sendable {
  private let report: @Sendable (DuplicateScanProgress) -> Void
  private let lock = NSLock()
  // Guarded by `lock`.
  private var last = Date.distantPast

  init(report: @escaping @Sendable (DuplicateScanProgress) -> Void) { self.report = report }

  func report(_ progress: DuplicateScanProgress) {
    lock.lock()
    let now = Date()
    guard now.timeIntervalSince(last) >= DuplicateScanner.progressInterval else {
      lock.unlock()
      return
    }
    last = now
    lock.unlock()
    report(progress)
  }
}
