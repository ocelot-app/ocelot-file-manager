import Foundation

/// Deep size of a folder. Reads directories
/// with `getattrlistbulk` — one syscall returns many entries with their
/// type, modification date and allocated size, several times faster than
/// `FileManager.enumerator` plus a resource-value fetch per entry.
///
/// Rules: symbolic links are counted as themselves, never followed; mount
/// points inside the tree are not crossed (a share mounted below the folder
/// is not this folder's size, and could hang); packages count as files (their
/// contents are summed, not listed as folders); unreadable folders are
/// skipped. A walk can be budgeted (entries / time) and reports a lower bound
/// when it stops early; subfolders up to `recordDepth` below the root are
/// reported with their own totals so entering them later is free, and a walk
/// reuses such totals it is given instead of walking those subfolders again.
public enum FolderSizer {
  public struct Totals: Sendable, Equatable {
    public var bytes: Int64
    public var files: Int
    public var folders: Int
    /// False when the budget stopped the walk: the numbers are a lower bound.
    public var complete: Bool
    /// Some folder below could not be read: a finished walk, yet the numbers
    /// are a lower bound, and another walk would find no more.
    public var hasUnreadable: Bool

    public init(
      bytes: Int64 = 0, files: Int = 0, folders: Int = 0, complete: Bool = true,
      hasUnreadable: Bool = false
    ) {
      self.bytes = bytes
      self.files = files
      self.folders = folders
      self.complete = complete
      self.hasUnreadable = hasUnreadable
    }
  }

  /// A finished subfolder of the walk, with the modification date it was measured under.
  public struct Subtotal: Sendable, Equatable {
    public var path: String
    public var mtime: TimeInterval
    public var result: Totals
  }

  public struct Budget: Sendable, Equatable {
    public var maxEntries: Int
    public var maxDuration: TimeInterval
    /// Properties: no limit, the number grows until the walk ends.
    public static let unlimited = Budget(maxEntries: .max, maxDuration: .infinity)
    /// List column: big trees (~/Library, node_modules) stop early with a lower bound.
    public static let listing = Budget(maxEntries: 200_000, maxDuration: 2)
    /// Idle finishing of a lower bound on screen: no entry limit, but a minute
    /// at most, so a tree of millions of files does not keep the disk busy forever.
    public static let finishing = Budget(maxEntries: .max, maxDuration: 60)
  }

  /// What a walk produced. A cancelled walk still returns the subfolders it finished.
  public struct Outcome: Sendable, Equatable {
    public var total: Totals
    public var subtotals: [Subtotal]
    /// Stopped by the caller (not by the budget): `total` is meaningless, `subtotals` are good.
    public var cancelled: Bool
  }

  /// A complete total for a subfolder (path, its own modification date) the walk may trust instead of walking it.
  public typealias Reuse = @Sendable (String, TimeInterval) -> Totals?

  /// Subfolders this many levels below the root get their own totals.
  public static let recordDepth = 2
  /// Live totals are reported at most this often.
  public static let progressInterval: TimeInterval = 0.25

  /// Stops a walk from another thread (cancellation of the task that awaits it).
  public final class StopFlag: @unchecked Sendable {
    // Written from the cancelling thread, read by the walking one: guarded by `lock`.
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public func stop() {
      lock.lock()
      stopped = true
      lock.unlock()
    }
    public var isStopped: Bool {
      lock.lock()
      defer { lock.unlock() }
      return stopped
    }
  }

  /// Walks off the caller's executor with background priority (macOS throttles
  /// background I/O, so a walk never competes with listings or copies).
  /// Cancelling the calling task stops the walk; the outcome is then marked
  /// `cancelled` and still carries the subfolders that were finished.
  public static func size(
    of url: URL, budget: Budget = .unlimited, reuse: Reuse? = nil,
    progress: (@Sendable (Totals) -> Void)? = nil
  ) async -> Outcome {
    let flag = StopFlag()
    let walk = Task.detached(priority: .background) {
      walkSync(url, budget: budget, reuse: reuse, stop: flag, progress: progress)
    }
    return await withTaskCancellationHandler {
      await walk.value
    } onCancel: {
      flag.stop()
    }
  }

  /// Synchronous core (also used by tests).
  public static func walkSync(
    _ root: URL, budget: Budget = .unlimited, reuse: Reuse? = nil, stop: StopFlag = StopFlag(),
    progressInterval: TimeInterval = progressInterval, progress: ((Totals) -> Void)? = nil
  ) -> Outcome {
    var walker = Walker(
      budget: budget, stop: stop, reuse: reuse, progressInterval: progressInterval,
      progress: progress)
    walker.run(root.path)
    return Outcome(total: walker.total, subtotals: walker.subtotals, cancelled: stop.isStopped)
  }
}

// MARK: - Walker

private struct Walker {
  /// One folder on the stack: its totals so far and what is left to read.
  struct Frame {
    let path: String
    let depth: Int
    let mtime: TimeInterval
    /// A package (`.app`, a Photos library) counts as ONE file whose bytes are
    /// its contents; folders inside it are walked under the same budget.
    let isPackage: Bool
    var result = FolderSizer.Totals()
    var pendingChildren: [Child] = []
  }

  struct Child {
    let path: String
    let mtime: TimeInterval
    let isPackage: Bool
  }

  let budget: FolderSizer.Budget
  let stop: FolderSizer.StopFlag
  let reuse: FolderSizer.Reuse?
  let progress: ((FolderSizer.Totals) -> Void)?
  let progressInterval: TimeInterval
  var total = FolderSizer.Totals()
  var subtotals: [FolderSizer.Subtotal] = []
  private var entries = 0
  /// Everything counted so far, finished folders and open ones alike: the
  /// live number only grows (frames fold into their parents only at the end).
  private var counted = FolderSizer.Totals()
  private let started = Date()
  private var lastProgress = Date()

  init(
    budget: FolderSizer.Budget, stop: FolderSizer.StopFlag, reuse: FolderSizer.Reuse?,
    progressInterval: TimeInterval = FolderSizer.progressInterval,
    progress: ((FolderSizer.Totals) -> Void)?
  ) {
    self.budget = budget
    self.stop = stop
    self.reuse = reuse
    self.progressInterval = progressInterval
    self.progress = progress
  }

  /// Depth-first with an explicit stack: a folder's total is final when its
  /// frame pops, which is when a subtotal can be recorded.
  mutating func run(_ rootPath: String) {
    // A root that cannot be opened (no access, gone, a link) has no size to
    // trust: an empty total marked complete would be cached as "0 bytes".
    guard BulkDirectoryReader.canOpen(rootPath) else {
      total = FolderSizer.Totals(complete: false)
      return
    }
    var stack = [Frame(path: rootPath, depth: 0, mtime: 0, isPackage: false)]
    stack[0].pendingChildren = read(rootPath, into: &stack[0].result)
    while var top = stack.popLast() {
      if shouldStop() {
        total = collapse(stack + [top])
        total.complete = false
        return
      }
      if let child = top.pendingChildren.popLast() {
        if addKnownTotal(of: child, to: &top) {
          stack.append(top)
          continue
        }
        stack.append(top)
        var frame = Frame(
          path: child.path, depth: top.depth + 1, mtime: child.mtime,
          isPackage: child.isPackage || top.isPackage)
        frame.pendingChildren = read(child.path, into: &frame.result)
        stack.append(frame)
        continue
      }
      // `top` is finished: record it (plain folders near the root only), fold it into its parent.
      if top.depth > 0, top.depth <= FolderSizer.recordDepth, !top.isPackage {
        subtotals.append(FolderSizer.Subtotal(path: top.path, mtime: top.mtime, result: top.result))
      }
      guard var parent = stack.popLast() else {
        total = top.result
        return
      }
      Self.fold(top, into: &parent)
      stack.append(parent)
    }
  }

  /// A subfolder near the root whose complete total is already known is not
  /// walked again: its total is added to `frame` instead. False when unknown.
  private mutating func addKnownTotal(of child: Child, to frame: inout Frame) -> Bool {
    guard frame.depth + 1 <= FolderSizer.recordDepth, !child.isPackage, !frame.isPackage,
      let known = reuse?(child.path, child.mtime), known.complete
    else { return false }
    frame.result.bytes += known.bytes
    frame.result.files += known.files
    frame.result.folders += known.folders + 1
    if known.hasUnreadable { frame.result.hasUnreadable = true }
    counted.bytes += known.bytes
    counted.files += known.files
    return true
  }

  /// A finished folder's totals join its parent's.
  private static func fold(_ child: Frame, into parent: inout Frame) {
    parent.result.bytes += child.result.bytes
    if child.result.hasUnreadable { parent.result.hasUnreadable = true }
    if child.isPackage && !parent.isPackage {
      parent.result.files += 1  // the package itself, its contents as bytes only
    } else {
      parent.result.files += child.result.files
      parent.result.folders += child.result.folders + 1
    }
  }

  /// Sums every unfinished frame (the budget ran out): a lower bound.
  private func collapse(_ frames: [Frame]) -> FolderSizer.Totals {
    var sum = FolderSizer.Totals()
    for frame in frames {
      sum.bytes += frame.result.bytes
      sum.files += frame.result.files
      sum.folders += frame.result.folders
      if frame.result.hasUnreadable { sum.hasUnreadable = true }
    }
    return sum
  }

  private mutating func shouldStop() -> Bool {
    if stop.isStopped { return true }
    if entries >= budget.maxEntries { return true }
    if budget.maxDuration.isFinite, Date().timeIntervalSince(started) >= budget.maxDuration {
      return true
    }
    return false
  }

  /// Reads one directory: files and links are added to `result`, plain
  /// subfolders are returned to be walked. An unreadable folder adds nothing
  /// and is noted.
  private mutating func read(_ path: String, into result: inout FolderSizer.Totals) -> [Child] {
    var children: [Child] = []
    let failure = BulkDirectoryReader.forEachEntry(in: path) { entry in
      entries += 1
      let childPath = path == "/" ? "/" + entry.name : path + "/" + entry.name
      switch entry.kind {
      case .directory where entry.isMountPoint:
        break  // another volume: not this folder's size
      case .directory:
        children.append(
          Child(
            path: childPath, mtime: entry.mtime,
            isPackage: Self.isPackage(name: entry.name, path: childPath)))
      case .other:
        result.files += 1
        result.bytes += entry.allocatedSize
        counted.files += 1
        counted.bytes += entry.allocatedSize
      }
      reportProgress()
      return !stop.isStopped
    }
    if failure == EACCES || failure == EPERM { result.hasUnreadable = true }
    return children
  }

  private mutating func reportProgress() {
    guard let progress, Date().timeIntervalSince(lastProgress) >= progressInterval else { return }
    lastProgress = Date()
    progress(counted)
  }

  /// Only folders with an extension can be packages (`.app`, `.rtfd`,
  /// `.photoslibrary`…): the LaunchServices lookup runs for those alone.
  static func isPackage(name: String, path: String) -> Bool {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
    return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]))?.isPackage
      == true
  }
}

// MARK: - getattrlistbulk

/// Thin, bounds-checked reader over `getattrlistbulk(2)`.
enum BulkDirectoryReader {
  struct Entry {
    enum Kind { case directory, other }
    let name: String
    let kind: Kind
    let mtime: TimeInterval
    let allocatedSize: Int64
    let isMountPoint: Bool
  }

  /// Big enough for hundreds of entries per call; reused for the whole directory.
  static let bufferSize = 256 * 1_024

  /// Whether `path` opens as a directory (no link followed).
  static func canOpen(_ path: String) -> Bool {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return false }
    close(fd)
    return true
  }

  /// Calls `body` for every entry; `body` returns false to stop early.
  /// Returns why the folder could not be opened, else 0.
  static func forEachEntry(in path: String, _ body: (Entry) -> Bool) -> Int32 {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return errno }
    defer { close(fd) }
    var request = attrlist()
    request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    request.commonattr =
      attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
      | attrgroup_t(ATTR_CMN_ERROR)
      | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
    request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
    request.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
    defer { buffer.deallocate() }
    while true {
      let count = getattrlistbulk(fd, &request, buffer, bufferSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
      guard count > 0 else { return 0 }
      var cursor = buffer
      let end = buffer + bufferSize
      for _ in 0..<count {
        guard let (entry, length) = parse(cursor, end: end) else { return 0 }
        if let entry, !body(entry) { return 0 }
        cursor += length
      }
    }
  }

  /// One packed group, in the order getattrlist(2) documents: length,
  /// returned-attribute set, error, name reference, object type,
  /// modification time, then the directory group (mount status) and the file
  /// group (allocated size). A group-specific field is present only when the
  /// returned set says so: directories carry no allocated size and files no
  /// mount status, even with FSOPT_PACK_INVAL_ATTRS (seen on APFS). Every
  /// field is 4-byte aligned and read unaligned, inside the group's bounds.
  /// Returns nil when the group would run past the buffer.
  private static func parse(_ start: UnsafeMutableRawPointer, end: UnsafeMutableRawPointer) -> (
    Entry?, Int
  )? {
    guard start + 4 <= end else { return nil }
    let length = Int(start.loadUnaligned(as: UInt32.self))
    guard length > 0, start + length <= end else { return nil }
    var reader = FieldReader(cursor: start + 4, end: start + length)
    guard let returned = reader.read(attribute_set_t.self),
      let error = reader.read(UInt32.self)
    else { return nil }
    let nameStart = reader.cursor  // the name offset is relative to its own field
    guard let nameOffset = reader.read(Int32.self),
      let nameLength = reader.read(UInt32.self),
      let objectType = reader.read(UInt32.self),
      let seconds = reader.read(Int.self),
      let nanoseconds = reader.read(Int.self)
    else { return nil }
    var mountStatus: UInt32 = 0
    if returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
      guard let value = reader.read(UInt32.self) else { return nil }
      mountStatus = value
    }
    var allocated: Int64 = 0
    if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
      guard let value = reader.read(Int64.self) else { return nil }
      allocated = value
    }

    let namePointer = nameStart + Int(nameOffset)
    let nameBytes = Int(nameLength)
    guard error == 0, nameBytes > 1, namePointer >= start, namePointer + nameBytes <= start + length
    else { return (nil, length) }
    let name = String(
      decoding: UnsafeRawBufferPointer(start: namePointer, count: nameBytes - 1), as: UTF8.self)
    guard name != ".", name != ".." else { return (nil, length) }
    let isDirectory = objectType == UInt32(VDIR.rawValue)
    let unixTime = TimeInterval(seconds) + TimeInterval(nanoseconds) / 1_000_000_000
    let entry = Entry(
      name: name, kind: isDirectory ? .directory : .other,
      mtime: unixTime - Date.timeIntervalBetween1970AndReferenceDate,
      allocatedSize: isDirectory ? 0 : max(0, allocated),
      isMountPoint: isDirectory && (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0)
    return (entry, length)
  }

  /// Sequential unaligned reads that refuse to cross the group's end.
  private struct FieldReader {
    var cursor: UnsafeMutableRawPointer
    let end: UnsafeMutableRawPointer

    mutating func read<T>(_ type: T.Type) -> T? {
      let size = MemoryLayout<T>.size
      guard cursor + size <= end else { return nil }
      let value = cursor.loadUnaligned(as: T.self)
      cursor += size
      return value
    }
  }
}
