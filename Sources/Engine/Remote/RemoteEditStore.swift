import Foundation

/// The copies of server files opened in other apps, and what each was when
/// it came down: `<root>/<hash of the remote URL>/<name>`, with a record
/// beside the folder (`<hash>.json`). They live in the app's data folder,
/// not the temporary one: a copy an app saved changes into is the only place
/// those changes exist until they are uploaded, and the system empties
/// temporary folders on its own schedule.
///
/// A file the server changed since gets a new copy in a folder of its own:
/// an app may still have the old one open, and what it saves there was made
/// from the old version. Both copies are followed, each with its own origin.
///
/// A changed copy is never deleted here: it stays until it is uploaded, and
/// discarding it moves it to the Trash.
struct RemoteEditStore: Sendable {
  static var defaultRoot: URL {
    PersistenceService.dataFolderURL.appendingPathComponent("ServerFiles", isDirectory: true)
  }

  /// A record is a few hundred bytes; anything larger is not one of ours.
  static let maxRecordBytes = 64 * 1_024
  /// More copies of one file than versions anyone opens in a month.
  private static let maxCopies = 1_000_000
  private static let recordExtension = "json"
  private static let snapshotExtension = "upload"

  let root: URL

  init(root: URL = RemoteEditStore.defaultRoot) { self.root = root }

  /// The folder exists from the start, so it can be watched before the
  /// first file is opened.
  func prepareRoot() {
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  // MARK: Records

  /// A file's size and date as `lstat` gives them; saving the file changes
  /// one or both.
  struct Stamp: Codable, Equatable, Sendable {
    let size: Int64
    let seconds: Int
    let nanoseconds: Int
  }

  struct Record: Codable, Equatable, Sendable {
    let remote: URL
    /// The server's version the copy holds: as downloaded, or as last uploaded.
    var server: RemoteVersion
    /// The copy as it was then.
    var baseline: Stamp
    /// The last time the file was opened from the server.
    var opened: Date
    /// Which copy of the file this is; nil for the first.
    var number: Int?

    var key: String { RemoteEditStore.key(for: remote, number: number) }
  }

  enum CopyState: Equatable {
    /// Nothing is at the copy's path.
    case missing
    case unchanged
    /// Saved since it came down; nil when the path no longer holds a
    /// regular file (a folder or a link took its place).
    case changed(Stamp?)
  }

  enum Failure: Error, Equatable, LocalizedError {
    case notAFile(String)
    case stillChanging(String)
    case hasChanges(String)

    var errorDescription: String? {
      switch self {
      case .notAFile(let name):
        return String(
          localized:
            "The copy of “\(NameDirection.isolated(name))” is no longer a file, so it cannot be uploaded."
        )
      case .stillChanging(let name):
        return String(
          localized:
            "“\(NameDirection.isolated(name))” is still being written. Try again in a moment.")
      case .hasChanges(let name):
        return String(
          localized:
            "The copy of “\(NameDirection.isolated(name))” has changes that are not on the server.")
      }
    }
  }

  /// The separator cannot be part of an address.
  static func key(for remote: URL, number: Int? = nil) -> String {
    let suffix = number.map { "\0\($0)" } ?? ""
    return TemporaryFolders.hashName(remote.absoluteString + suffix)
  }

  /// The copy's name: the remote file's own, so apps show the name the user
  /// knows. A name that would lead out of the copy's folder is not used.
  static func fileName(for remote: URL) -> String {
    let name = remote.lastPathComponent
    let leavesFolder = name == "." || name == ".." || name.contains("/") || name.contains("\0")
    return name.isEmpty || leavesFolder ? fallbackName : name
  }

  private static let fallbackName = "download"
  /// The one file the system itself adds to a folder that was looked at.
  private static let folderViewFile = ".DS_Store"

  private func folder(forKey key: String) -> URL {
    root.appendingPathComponent(key, isDirectory: true)
  }

  func fileURL(for record: Record) -> URL {
    folder(forKey: record.key).appendingPathComponent(Self.fileName(for: record.remote))
  }

  /// The folder of the newest copy, or of the first one to come.
  func folder(for remote: URL) -> URL {
    folder(forKey: record(for: remote)?.key ?? Self.key(for: remote))
  }

  func fileURL(for remote: URL) -> URL {
    folder(for: remote).appendingPathComponent(Self.fileName(for: remote))
  }

  private func recordURL(forKey key: String) -> URL {
    root.appendingPathComponent(key).appendingPathExtension(Self.recordExtension)
  }

  private func snapshotFolder(for record: Record) -> URL {
    root.appendingPathComponent(record.key).appendingPathExtension(Self.snapshotExtension)
  }

  func record(forKey key: String) -> Record? { record(at: recordURL(forKey: key)) }

  /// The newest copy's record.
  func record(for remote: URL) -> Record? { records(of: remote).first }

  /// The records of every copy of one file, the newest first.
  func records(of remote: URL) -> [Record] {
    records().filter { $0.remote == remote }.sorted { ($0.number ?? 0) > ($1.number ?? 0) }
  }

  /// Every record that reads as one of ours.
  func records() -> [Record] {
    recordFiles().compactMap { record(at: $0) }
  }

  private func recordFiles() -> [URL] {
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    return entries.filter { $0.pathExtension == Self.recordExtension }
  }

  /// The folder is the user's to write, so a record is read as foreign data:
  /// size-capped, and it must name the remote address its own file name is
  /// the hash of. The copy's path is always derived, never read from it.
  private func record(at file: URL) -> Record? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: Self.maxRecordBytes + 1),
      data.count <= Self.maxRecordBytes,
      let record = try? JSONDecoder().decode(Record.self, from: data),
      !record.remote.isFileURL,
      record.number.map({ (1...Self.maxCopies).contains($0) }) ?? true,
      record.key == file.deletingPathExtension().lastPathComponent
    else { return nil }
    return record
  }

  func save(_ record: Record) throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(record)
    try data.write(to: recordURL(forKey: record.key), options: .atomic)
  }

  // MARK: State

  /// Nil unless `url` is a regular file; a link is never followed.
  static func stamp(of url: URL) -> Stamp? {
    var status = stat()
    guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
    return Stamp(
      size: Int64(status.st_size), seconds: status.st_mtimespec.tv_sec,
      nanoseconds: status.st_mtimespec.tv_nsec)
  }

  func state(of record: Record) -> CopyState {
    let file = fileURL(for: record)
    guard FSIdentity.exists(file) else { return .missing }
    guard let stamp = Self.stamp(of: file) else { return .changed(nil) }
    return stamp == record.baseline ? .unchanged : .changed(stamp)
  }

  /// Removes the copy at `file` only while it is still the save `baseline`
  /// names. The app that has it open can save at any moment, so the copy
  /// first moves out of that app's reach and is looked at there; a save
  /// found then goes back to its place. False when the copy was kept.
  @discardableResult
  static func removeUnchanged(_ file: URL, since baseline: Stamp) -> Bool {
    guard FSIdentity.exists(file) else { return true }
    let fm = FileManager.default
    let aside = file.deletingLastPathComponent().appendingPathComponent(
      StagingLedger.stagingName())
    lchflags(file.path, 0)  // a locked file cannot be renamed
    guard (try? fm.moveItem(at: file, to: aside)) != nil else { return false }
    if stamp(of: aside) == baseline {
      unlink(aside.path)
      return true
    }
    // Saved once more meanwhile: that newer save has the place, and this
    // one goes where it can be had back.
    if FileCopier.placeExclusively(aside, at: file) != 0 { try? trash(aside) }
    return false
  }

  // MARK: Downloads

  /// Takes a fresh download in as the copy of `remote` and records it. A
  /// copy of an older version stays where it is, with its record: an app
  /// that still has it open must not have the origin moved under its next
  /// save, which would then replace the newer version unasked. A copy that
  /// holds changes is never replaced (`Failure.hasChanges`); one that
  /// stands there without a record may hold some, and goes to the Trash.
  func adopt(_ download: URL, of remote: URL, version: RemoteVersion, now: Date = Date()) throws
    -> Record
  {
    let fm = FileManager.default
    let known = record(for: remote)
    let isNewer = known.map { version.differs(from: $0.server) } ?? false
    var record = Record(
      remote: remote, server: version, baseline: Stamp(size: 0, seconds: 0, nanoseconds: 0),
      opened: now, number: known?.number)
    if isNewer { record.number = (known?.number ?? 0) + 1 }
    let target = fileURL(for: record)
    try fm.createDirectory(at: folder(forKey: record.key), withIntermediateDirectories: true)
    if let known, !isNewer {
      if case .changed = state(of: known) {
        throw Failure.hasChanges(Self.fileName(for: remote))
      }
      guard Self.removeUnchanged(target, since: known.baseline) else {
        throw Failure.hasChanges(Self.fileName(for: remote))
      }
    } else if FSIdentity.exists(target) {
      try Self.trash(target)
    }
    try fm.moveItem(at: download, to: target)
    guard let stamp = Self.stamp(of: target) else {
      throw Failure.notAFile(Self.fileName(for: remote))
    }
    record.baseline = stamp
    try save(record)
    return record
  }

  // MARK: Uploads

  /// A copy of the changed file for an upload to read, under the file's own
  /// name in a folder of its own: the app that owns the file may save again
  /// while the upload runs, and the server must get one whole save. The
  /// stamp is the save that was copied.
  func snapshot(of record: Record) throws -> (file: URL, stamp: Stamp) {
    let fm = FileManager.default
    let name = Self.fileName(for: record.remote)
    let source = fileURL(for: record)
    guard let before = Self.stamp(of: source) else { throw Failure.notAFile(name) }
    let folder = snapshotFolder(for: record)
    try? fm.removeItem(at: folder)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let copy = folder.appendingPathComponent(name)
    do {
      try fm.copyItem(at: source, to: copy)
    } catch {
      try? fm.removeItem(at: folder)
      throw error
    }
    // A save that landed during the copy, or a link swapped in for the file.
    guard Self.stamp(of: source) == before, Self.stamp(of: copy)?.size == before.size else {
      try? fm.removeItem(at: folder)
      throw Failure.stillChanging(name)
    }
    return (copy, before)
  }

  func removeSnapshot(of record: Record) {
    try? FileManager.default.removeItem(at: snapshotFolder(for: record))
  }

  // MARK: Letting go

  /// The copy and its folder go to the Trash, where the changes can still
  /// be had back; the record goes.
  func discard(_ record: Record) throws {
    let folder = folder(forKey: record.key)
    if FSIdentity.exists(folder) {
      try Self.trash(folder)
    }
    forget(record)
  }

  /// Through `FileOperations`, as every other trashing in the app: a volume
  /// without a Trash refuses, and nothing is deleted instead.
  private static func trash(_ item: URL) throws {
    _ = try FileOperations().trash([item])
  }

  private func forget(_ record: Record) {
    let fm = FileManager.default
    try? fm.removeItem(at: recordURL(forKey: record.key))
    removeSnapshot(of: record)
  }

  /// Lets go of a record whose copy is gone. Other files an app saved into
  /// its folder (an export beside the original, a save made this moment) are
  /// the user's: then the folder goes to the Trash.
  private func retire(_ record: Record) {
    removeOrTrash(folder(forKey: record.key))
    forget(record)
  }

  /// An empty folder is removed; anything in it may be the user's and goes
  /// to the Trash. Hidden files count: a copy may itself have a hidden name.
  private func removeOrTrash(_ item: URL) {
    let fm = FileManager.default
    let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    let names = (try? fm.contentsOfDirectory(atPath: item.path)) ?? []
    if isFolder, names.allSatisfy({ $0 == Self.folderViewFile }) {
      try? fm.removeItem(at: item)
    } else {
      try? Self.trash(item)
    }
  }

  /// A record outlives its unused copy by this long. The app the file was
  /// opened in may still hold it and save again: with the record, that save
  /// is a change to upload; without one it would be a file nobody knows,
  /// never sent to the server.
  static let recordKept: TimeInterval = 30 * 24 * 60 * 60

  /// When the copy was last opened from the server or saved, whichever is
  /// later: an upload makes the save the baseline.
  private func lastUse(of record: Record) -> Date {
    let saved = Date(timeIntervalSince1970: TimeInterval(record.baseline.seconds))
    return max(record.opened, saved)
  }

  /// Launch-time cleanup. An unchanged copy nobody used for `age` is
  /// removed, its record and folder only after `recordKept`; leftovers of
  /// uploads go; changed copies stay however old they are. A folder without
  /// a record cannot be told from a changed copy, so it is never deleted:
  /// it goes to the Trash.
  func sweep(olderThan age: TimeInterval = TemporaryFolders.maxAge, now: Date = Date()) {
    let fm = FileManager.default
    var kept: Set<String> = []
    for record in records() {
      let state = state(of: record)
      let idle = now.timeIntervalSince(lastUse(of: record))
      if state == .missing || state == .unchanged, idle > Self.recordKept {
        // Kept when a save landed since the state was read.
        if Self.removeUnchanged(fileURL(for: record), since: record.baseline) {
          retire(record)
          continue
        }
      } else if state == .unchanged, idle > age {
        Self.removeUnchanged(fileURL(for: record), since: record.baseline)
      }
      kept.insert(record.key)
    }
    let entries =
      (try? fm.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    for entry in entries {
      let key = entry.deletingPathExtension().lastPathComponent
      switch entry.pathExtension {
      // No upload runs at launch: a snapshot here was left by a run that ended.
      case Self.snapshotExtension: try? fm.removeItem(at: entry)
      case Self.recordExtension: if !kept.contains(key) { try? fm.removeItem(at: entry) }
      default: if !kept.contains(key) { removeOrTrash(entry) }
      }
    }
  }
}
