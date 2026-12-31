import Foundation

/// Extracts entries into a per-archive temp folder so Quick Look, Open, Copy
/// and drag can work with real files. The folder name hashes the archive's
/// identity (path + mtime + size), so a rewritten archive gets a fresh folder.
///
/// An extracted file is reused while it is as extracted: its entry's size
/// and its entry's date, which extraction gives it. An app that saves it
/// (it was opened from the archive) changes the date, so the edit is never
/// handed out as the archive's content, and never overwritten either: it is
/// moved to `edited` first and named to the caller.
public struct ArchiveMaterializer: Sendable {
  public static let defaultRoot = TemporaryFolders.root
    .appendingPathComponent("Archives", isDirectory: true)

  public let root: URL
  /// Asked before a run writes: what does not fit is refused at once.
  let space: VolumeSpace

  public init(root: URL = ArchiveMaterializer.defaultRoot, space: VolumeSpace = .system) {
    self.root = root
    self.space = space
  }

  /// Part of every folder name: folders an older layout left are never read
  /// as this one's, and the launch purge leaves them, as they have no list
  /// that says what in them was changed. Version 2 stamps dates;
  /// version 3 gives files the archive's quarantine mark and execute bits;
  /// version 4 lists what it extracted for the launch purge.
  static let layoutVersion = "4"

  /// Where changed extractions are kept, beside the extraction folders.
  public var edited: URL { root.appendingPathComponent("Edited", isDirectory: true) }

  public func folder(for opened: ArchiveIndexCache.Opened) -> URL {
    root.appendingPathComponent(Self.folderName(for: opened), isDirectory: true)
  }

  static func folderName(for opened: ArchiveIndexCache.Opened) -> String {
    TemporaryFolders.hashName("\(layoutVersion)|\(opened.key)")
  }

  /// Local path an entry lands at (whether or not it was extracted yet).
  public func localURL(for entry: ArchiveEntry, in opened: ArchiveIndexCache.Opened) -> URL {
    folder(for: opened).appendingPathComponent(entry.path, isDirectory: entry.isDirectory)
  }

  /// Extracts what is missing and returns the local URLs in the same order.
  /// Directories are created, their subtree extracted. `keptEdit` hears
  /// where each changed extraction went before a fresh one took its place,
  /// `leftOut` what a folder holds and its extraction does not.
  /// Runs on one archive take turns (Quick Look, a drag and Extract Here may
  /// ask at once): each would take the other's file in progress for an edit.
  public func materialize(
    _ entries: [ArchiveEntry], from opened: ArchiveIndexCache.Opened, password: String?,
    progress: (_ done: Int64, _ total: Int64) -> Void = { _, _ in },
    keptEdit: (URL) -> Void = { _ in },
    leftOut: (LeftOutItems) -> Void = { _ in }
  ) throws -> [URL] {
    let locals = try Self.runs.serially(folder(for: opened).path) {
      try materializeAlone(
        entries, from: opened, password: password, progress: progress, keptEdit: keptEdit)
    }
    var left = LeftOutItems()
    for entry in entries where entry.isDirectory {
      left.add(LeftOutItems(among: opened.index.subtree(of: entry.path)))
      if entry.path.isEmpty { left.unsafeNames += opened.index.rejectedNames }
    }
    if !left.isEmpty { leftOut(left) }
    return locals
  }

  static let runs = KeyedSerialRuns()

  private func materializeAlone(
    _ entries: [ArchiveEntry], from opened: ArchiveIndexCache.Opened, password: String?,
    progress: (_ done: Int64, _ total: Int64) -> Void,
    keptEdit: (URL) -> Void
  ) throws -> [URL] {
    discardUnfinishedRun(in: opened)
    var files: [ArchiveEntry] = []
    var seen = Set<String>()
    for entry in entries {
      // A link asked for by itself is refused by the reader; inside a folder
      // it is left out, and the caller hears of it.
      let members =
        entry.isDirectory
        ? opened.index.subtree(of: entry.path).filter { $0.special == nil } : [entry]
      for member in members where !member.isDirectory && seen.insert(member.path).inserted {
        files.append(member)
      }
    }
    try Self.checkNamesAreDistinctOnDisk(files)
    let fm = FileManager.default
    for entry in entries where entry.isDirectory {
      try fm.createDirectory(
        at: localURL(for: entry, in: opened), withIntermediateDirectories: true)
    }
    var missing: [ArchiveEntry] = []
    for file in files {
      let local = localURL(for: file, in: opened)
      switch Self.state(of: local, for: file) {
      case .asExtracted: continue
      case .absent: break
      case .changed: keptEdit(try setAside(local, entry: file, opened: opened))
      }
      missing.append(file)
    }
    let total = ArchiveEntry.totalFileSize(of: missing)
    try checkSpace(for: SpaceNeed(bytes: total, items: missing.count))
    var done: Int64 = 0
    progress(0, total)
    if !missing.isEmpty { try opened.checkIsSameFile() }
    try noteRun(of: missing, in: opened)
    do {
      try opened.reader.extract(
        missing, password: password, destination: { localURL(for: $0, in: opened) },
        progress: { bytes in
          done += bytes
          progress(done, total)
        })
      // Written anew while it was read.
      if !missing.isEmpty { try opened.checkIsSameFile() }
      try applyOrigin(
        files: missing, folders: entries.filter(\.isDirectory), under: folder(for: opened),
        archive: opened.archiveFile)
    } catch {
      discard(missing, in: opened)
      throw error
    }
    for file in missing { Self.stamp(localURL(for: file, in: opened), for: file) }
    listExtracted(missing, in: opened)
    try? FileManager.default.removeItem(at: runNote(for: opened))
    return entries.map { localURL(for: $0, in: opened) }
  }

  /// Quick Look, Open, a copy or a drag would otherwise fill the startup
  /// disk with an archive too large for it before saying anything.
  private func checkSpace(for need: SpaceNeed) throws {
    guard need.bytes > 0 else { return }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let shortfall = SpaceCheck.shortfall(of: need, onVolumeOf: root, space: space) {
      throw shortfall
    }
  }

  /// The files a run is about to write, noted beside the extraction folder
  /// until they are stamped: a run the app did not live to finish leaves
  /// them unstamped, and the next run must not take them for edits.
  private func runNote(for opened: ArchiveIndexCache.Opened) -> URL {
    root.appendingPathComponent(Self.folderName(for: opened) + "." + Self.runNoteExtension)
  }

  static let runNoteExtension = "run"

  private func noteRun(of files: [ArchiveEntry], in opened: ArchiveIndexCache.Opened) throws {
    guard !files.isEmpty else { return }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = files.map(\.path).joined(separator: "\n")
    try Data(paths.utf8).write(to: runNote(for: opened), options: .atomic)
  }

  /// Every file the noted run was writing was absent before it (or set
  /// aside), so whatever stands there now is that run's own.
  private func discardUnfinishedRun(in opened: ArchiveIndexCache.Opened) {
    let note = runNote(for: opened)
    guard let data = try? Data(contentsOf: note) else { return }
    let folder = folder(for: opened)
    for path in String(decoding: data, as: UTF8.self).split(separator: "\n") {
      // Only inside the folder: the note is a file anyone with the user's rights could edit.
      guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { continue }
      unlink(folder.appendingPathComponent(String(path)).path)
    }
    try? FileManager.default.removeItem(at: note)
  }

  /// The index keeps `a.txt` and `A.txt` (or `Straße` and `Strasse`) apart;
  /// the volume does not, so one would overwrite the other and `isFresh`
  /// could then serve the wrong entry's bytes. Such a pair is refused with
  /// both names. The paths are distinct strings here (`seen` in the caller).
  /// A file that has the name of a folder (`docs` beside `Docs/guide.txt`)
  /// is such a pair too: one name on the disk cannot be both.
  static func checkNamesAreDistinctOnDisk(_ files: [ArchiveEntry], folders: [ArchiveEntry] = [])
    throws
  {
    if let clash = FileNameKey.firstClash(in: files.map(\.path)) {
      throw sameOnDisk(clash.second, clash.first)
    }
    if let clash = firstFileNamedAsAFolder(files, folders: folders) {
      throw sameOnDisk(clash.file, clash.folder)
    }
  }

  private static func sameOnDisk(_ one: String, _ other: String) -> ArchiveReadError {
    .unsupportedEntry(
      String(
        localized:
          "“\(NameDirection.isolated(one))” and “\(NameDirection.isolated(other))” would be the same file on this disk; extract one at a time"
      ))
  }

  /// The folders are the ones the archive lists and every folder a file or
  /// a listed folder lies in.
  private static func firstFileNamedAsAFolder(_ files: [ArchiveEntry], folders: [ArchiveEntry])
    -> (file: String, folder: String)?
  {
    var folderByKey: [String: String] = [:]
    /// Stops at a folder that is noted: its parents were noted with it.
    func note(_ folder: String) {
      var path = folder
      while !path.isEmpty, path != "/" {
        let key = FileNameKey.key(path, caseSensitive: false)
        guard folderByKey[key] == nil else { return }
        folderByKey[key] = path
        path = (path as NSString).deletingLastPathComponent
      }
    }
    for folder in folders { note(folder.path) }
    for file in files { note((file.path as NSString).deletingLastPathComponent) }
    for file in files {
      if let folder = folderByKey[FileNameKey.key(file.path, caseSensitive: false)] {
        return (file.path, folder)
      }
    }
    return nil
  }

  enum State: Equatable {
    case absent
    /// A regular file of the entry's size with the entry's date.
    case asExtracted
    /// Something else: a file an app saved, or a run that never finished.
    case changed
  }

  /// One `lstat`: archives of 100 000 files are checked on every Open.
  static func state(of url: URL, for entry: ArchiveEntry) -> State {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { return .absent }
    let stamp = Self.stampTime(for: entry)
    guard status.st_mode & S_IFMT == S_IFREG,
      status.st_mtimespec.tv_sec == stamp.tv_sec, status.st_mtimespec.tv_nsec == stamp.tv_nsec
    else { return .changed }
    let onDisk = Int64(status.st_size)
    // A zip entry whose size wrapped at 32 bits comes out larger than listed.
    let sizeMatches =
      onDisk == entry.size || (onDisk > entry.size && (onDisk - entry.size) % sizeWrap == 0)
    return sizeMatches ? .asExtracted : .changed
  }

  /// The entry's date, or a fixed one for an undated entry: never the
  /// moment of extraction, which a save could not be told apart from. A date
  /// the disk cannot keep (an archive may claim any) counts as undated, or
  /// the file could never be found as extracted.
  static func stampTime(for entry: ArchiveEntry) -> Darwin.timespec {
    var time = (entry.modified ?? undated).timeIntervalSince1970
    if !storableDates.contains(time) { time = undated.timeIntervalSince1970 }
    let seconds = time.rounded(.down)
    let nanoseconds = ((time - seconds) * 1_000_000_000).rounded(.down)
    return Darwin.timespec(
      tv_sec: Int(exactly: seconds) ?? 0, tv_nsec: Int(exactly: nanoseconds) ?? 0)
  }

  private static let undated = Date(timeIntervalSinceReferenceDate: 0)
  /// 1904 to 2200 in seconds since 1970: what every disk format stores (APFS
  /// keeps 1678–2262, HFS+ starts at 1904), and far from any overflow.
  private static let storableDates: ClosedRange<TimeInterval> = -2_082_844_800...7_258_118_400

  /// A file whose date cannot be set stays unstamped: it is extracted again
  /// next time, which costs time, never correctness.
  static func stamp(_ url: URL, for entry: ArchiveEntry) {
    var times = [Darwin.timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), stampTime(for: entry)]
    _ = utimensat(AT_FDCWD, url.path, &times, AT_SYMLINK_NOFOLLOW)
  }

  /// After a failed or cancelled run, its files go: one cut short has the
  /// right name and may have the right size. They were all absent before
  /// the run (or set aside), so whatever is there now is the run's own.
  private func discard(_ files: [ArchiveEntry], in opened: ArchiveIndexCache.Opened) {
    for file in files { unlink(localURL(for: file, in: opened).path) }
  }

  /// Moves a changed extraction out of the extraction folder, under the
  /// same relative path, keep-both numbered when one is kept there already.
  private func setAside(_ url: URL, entry: ArchiveEntry, opened: ArchiveIndexCache.Opened) throws
    -> URL
  {
    let wanted = edited.appendingPathComponent(Self.folderName(for: opened), isDirectory: true)
      .appendingPathComponent(entry.path)
    let parent = wanted.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let kept = KeepBothNamer.uniqueURL(for: wanted, in: parent) { FSIdentity.exists($0) }
    try FileManager.default.moveItem(at: url, to: kept)
    return kept
  }

  /// Where a 32-bit size field wraps (ZipReader+Wrapped).
  private static let sizeWrap: Int64 = 1 << 32
}

/// Work on one key at a time; different keys run side by side. A key's lock
/// lives only while someone holds or waits for it.
final class KeyedSerialRuns: @unchecked Sendable {
  private final class Slot {
    let lock = NSLock()
    var users = 0
  }

  private let lock = NSLock()
  // Guarded by `lock`.
  private var slots: [String: Slot] = [:]

  func serially<T>(_ key: String, _ work: () throws -> T) rethrows -> T {
    let slot = enter(key)
    slot.lock.lock()
    defer {
      slot.lock.unlock()
      leave(key)
    }
    return try work()
  }

  private func enter(_ key: String) -> Slot {
    lock.lock()
    defer { lock.unlock() }
    let slot = slots[key] ?? Slot()
    slot.users += 1
    slots[key] = slot
    return slot
  }

  private func leave(_ key: String) {
    lock.lock()
    defer { lock.unlock() }
    guard let slot = slots[key] else { return }
    slot.users -= 1
    if slot.users == 0 { slots[key] = nil }
  }
}
