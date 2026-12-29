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
  /// Files that vanished, could not be read or changed during the scan.
  public let skipped: Int
  /// Folders that could not be listed: how many files are in them is not known.
  public let unreadableFolders: Int
  /// Files on a network volume whose server stopped answering.
  public let unanswered: Int
  /// Cloud files not on this Mac (iCloud, File Provider): never downloaded to be hashed.
  public let notDownloaded: Int

  public var wastedBytes: Int64 { groups.reduce(0) { $0 &+ $1.wastedBytes } }

  /// Every file met was compared: only then does an empty result mean that
  /// there are no duplicates.
  public var isComplete: Bool {
    skipped == 0 && unreadableFolders == 0 && unanswered == 0 && notDownloaded == 0
  }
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
      unreadableFolders: tally.unreadableFolders.count, unanswered: tally.unanswered,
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
    /// By path: roots that overlap meet the same folder twice.
    var unreadableFolders = Set<String>()
    var unanswered = 0
    var notDownloaded = 0
  }

  // MARK: Hashing

  /// Groups `files` by the SHA-256 of their first `bytes` bytes; files that
  /// cannot be read are counted by cause and left out.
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
      do {
        result[try await hash(file, bytes: bytes), default: []].append(file)
      } catch is CancellationError {
        throw CancellationError()
      } catch FileSystemError.timedOut {
        tally.unanswered += 1
      } catch {
        tally.skipped += 1
      }
    }
    return result
  }

  private static func hash(_ file: Candidate, bytes: Int64) async throws -> String {
    let url = file.url
    guard file.onNetwork else { return try sha256(of: url, bytes: bytes) }
    return try await untilStalled(
      limit: stallLimit, atMost: longestRead(bytes: bytes), path: url.path
    ) { pulse in
      try sha256(of: url, bytes: bytes) { try pulse.beat() }
    }
  }

  /// SHA-256 of the first `bytes` bytes, read in slices. Opened without
  /// following a link and checked to be a regular file AFTER opening: a file
  /// swapped for a link or a FIFO since the listing is refused, never read.
  /// `onSlice` runs before each slice and stops the read by throwing.
  static func sha256(
    of url: URL, bytes: Int64, onSlice: () throws -> Void = { try Task.checkCancellation() }
  ) throws -> String {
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
      try onSlice()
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
