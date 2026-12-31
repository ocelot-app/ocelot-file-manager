import Foundation

/// The copies of archive files opened in other apps, and what each was when
/// it was taken out: `<root>/<hash of the archive's path and the entry's
/// path>/<name>`, with a record beside the folder (`<hash>.json`). They
/// live in the app's data folder, not the temporary one: a copy an app saved
/// changes into is the only place those changes exist until they are in the
/// archive, and the system empties temporary folders on its own schedule.
///
/// A changed copy the user gave no answer about is never deleted and never
/// moved, however old it is.
struct ArchiveEditStore: Sendable {
  static var defaultRoot: URL {
    PersistenceService.dataFolderURL.appendingPathComponent("ArchiveFiles", isDirectory: true)
  }

  /// A record is a few hundred bytes plus two paths; anything larger is not one of ours.
  static let maxRecordBytes = 64 * 1_024
  private static let recordExtension = "json"
  private static let snapshotExtension = "update"

  let root: URL

  init(root: URL = ArchiveEditStore.defaultRoot) { self.root = root }

  /// The folder exists from the start, so it can be watched before the
  /// first file is opened.
  func prepareRoot() {
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  // MARK: Records

  typealias Stamp = RemoteEditStore.Stamp

  struct Record: Codable, Equatable, Sendable {
    /// The archive's path as the pane named it.
    let archive: String
    /// The entry's path as the archive's index has it.
    let entryPath: String
    /// The entry the copy holds: as extracted, or as last written into the archive.
    var entry: ArchiveEntryMark
    /// The copy as it was then.
    var baseline: Stamp
    /// The last time the file was opened from the archive.
    var opened: Date
    /// The save the user chose not to put into the archive. The answer is
    /// about that save alone: what the app saves afterwards is new work.
    var declinedSave: Stamp?
    /// The copy's changes were saved to a file outside the archive: the
    /// copy is settled, and it is not what the entry holds.
    var differsFromEntry = false

    var key: String { ArchiveEditStore.key(archive: archive, entryPath: entryPath) }
    var archiveFile: URL { URL(fileURLWithPath: archive) }
    var name: String { ArchiveEditStore.fileName(for: entryPath) }

    /// Whether the user gave up the save with `stamp`.
    func isDeclined(_ stamp: Stamp?) -> Bool { stamp != nil && stamp == declinedSave }
  }

  enum CopyState: Equatable {
    /// Nothing is at the copy's path.
    case missing
    case unchanged
    /// Saved since it was taken out; nil when the path no longer holds a
    /// regular file (a folder or a link took its place).
    case changed(Stamp?)
  }

  /// Why a copy could not be read as one whole save. Never shown: the
  /// caller looks at the copy again later.
  enum Failure: Error, Equatable {
    case notAFile(String)
    case stillChanging(String)
  }

  /// The two paths as they are: names that differ only by case, or by the
  /// form of an accented letter, are two entries and get two copies. The
  /// separator cannot be part of a path.
  static func key(archive: String, entryPath: String) -> String {
    TemporaryFolders.hashName(archive + "\0" + entryPath)
  }

  /// The copy's name: the entry's own, so apps show the name the user
  /// knows. A name that would lead out of the copy's folder is not used.
  static func fileName(for entryPath: String) -> String {
    let name = entryPath.split(separator: "/").last.map(String.init) ?? ""
    let leavesFolder = name == "." || name == ".." || name.contains("\0")
    return name.isEmpty || leavesFolder ? fallbackName : name
  }

  private static let fallbackName = "file"
  /// The one file the system itself adds to a folder that was looked at.
  private static let folderViewFile = ".DS_Store"

  func folder(forKey key: String) -> URL {
    root.appendingPathComponent(key, isDirectory: true)
  }

  func fileURL(for record: Record) -> URL {
    folder(forKey: record.key).appendingPathComponent(record.name)
  }

  private func recordURL(forKey key: String) -> URL {
    root.appendingPathComponent(key).appendingPathExtension(Self.recordExtension)
  }

  private func snapshotFolder(forKey key: String) -> URL {
    root.appendingPathComponent(key).appendingPathExtension(Self.snapshotExtension)
  }

  func record(forKey key: String) -> Record? { record(at: recordURL(forKey: key)) }

  /// Every record that reads as one of ours.
  func records() -> [Record] {
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    return entries.filter { $0.pathExtension == Self.recordExtension }.compactMap { record(at: $0) }
  }

  /// The folder is the user's to write, so a record is read as foreign data:
  /// size-capped, and it must name the paths its own file name is the hash
  /// of. The copy's path is always derived, never read from it.
  private func record(at file: URL) -> Record? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: Self.maxRecordBytes + 1),
      data.count <= Self.maxRecordBytes,
      let record = try? JSONDecoder().decode(Record.self, from: data),
      record.archive.hasPrefix("/"),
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

  func state(of record: Record) -> CopyState {
    let file = fileURL(for: record)
    guard FSIdentity.exists(file) else { return .missing }
    guard let stamp = RemoteEditStore.stamp(of: file) else { return .changed(nil) }
    return stamp == record.baseline ? .unchanged : .changed(stamp)
  }

  // MARK: Opening

  struct Adoption: Equatable, Sendable {
    let file: URL
    let record: Record
    /// The copy holds changes the user gave no answer about: it was handed
    /// out as it is, and the question is still owed.
    let holdsChanges: Bool
  }

  /// Makes `extracted` (a file just taken out of the archive) the copy to
  /// open in another app, and records it. `extracted` itself stays.
  /// - A copy with changes nobody answered about is handed out as it is.
  /// - An unchanged copy of the same entry is reused.
  /// - Anything else gives way to a fresh copy: an unchanged copy of an
  ///   older entry, and changes the user chose not to keep.
  func adopt(
    _ extracted: URL, archive: URL, entry: ArchiveEntry, now: Date = Date()
  ) throws -> Adoption {
    let fm = FileManager.default
    let mark = ArchiveEntryMark(entry)
    let key = Self.key(archive: archive.path, entryPath: entry.path)
    var record = Record(
      archive: archive.path, entryPath: entry.path, entry: mark,
      baseline: Stamp(size: 0, seconds: 0, nanoseconds: 0), opened: now)
    let target = fileURL(for: record)
    if let known = self.record(forKey: key) {
      let state = state(of: known)
      if state == .unchanged, known.entry.isSameEntry(as: mark), !known.differsFromEntry {
        var reopened = known
        reopened.opened = now
        reopened.declinedSave = nil
        try save(reopened)
        return Adoption(file: target, record: reopened, holdsChanges: false)
      }
      guard removeSettledCopy(of: known, state: state) else {
        return Adoption(file: target, record: known, holdsChanges: true)
      }
    } else if FSIdentity.exists(target) {
      try keepUnknown(target, unlessSameAs: extracted)
    }
    try fm.createDirectory(at: folder(forKey: key), withIntermediateDirectories: true)
    // A clone where the volume makes them; dates, the execute bit and the
    // quarantine mark come with it.
    try fm.copyItem(at: extracted, to: target)
    guard let stamp = RemoteEditStore.stamp(of: target) else {
      throw Failure.notAFile(record.name)
    }
    record.baseline = stamp
    try save(record)
    return Adoption(file: target, record: record, holdsChanges: false)
  }

  /// Removes a copy with nothing to lose: unchanged, or as it was when the
  /// user gave its changes up. False when it holds other changes and stays,
  /// also when the app saved them this very moment.
  private func removeSettledCopy(of record: Record, state: CopyState) -> Bool {
    switch state {
    case .missing: return true
    case .unchanged:
      return RemoteEditStore.removeUnchanged(fileURL(for: record), since: record.baseline)
    case .changed(let stamp):
      guard let stamp, record.isDeclined(stamp) else { return false }
      return RemoteEditStore.removeUnchanged(fileURL(for: record), since: stamp)
    }
  }

  /// A file at the copy's place that no record names (the record was lost,
  /// or never written) may hold someone's work: unless it is byte for byte
  /// what the archive holds, it stays in the folder under a free name.
  private func keepUnknown(_ target: URL, unlessSameAs extracted: URL) throws {
    let fm = FileManager.default
    if (try? FileComparison.sameBytes(target, extracted)) == true {
      Self.removeLocked(target)
      return
    }
    let folder = target.deletingLastPathComponent()
    let free = KeepBothNamer.uniqueURL(for: target, in: folder) { FSIdentity.exists($0) }
    lchflags(target.path, 0)  // a locked file cannot be renamed
    try fm.moveItem(at: target, to: free)
  }

  // MARK: Updates

  /// A copy of the changed file for an update to read, under the file's own
  /// name in a folder of its own: the app that owns the file may save again
  /// while the archive is written, and the archive must get one whole save.
  /// The stamp is the save that was copied.
  func snapshot(of record: Record) throws -> (file: URL, stamp: Stamp) {
    let fm = FileManager.default
    let source = fileURL(for: record)
    guard let before = RemoteEditStore.stamp(of: source) else {
      throw Failure.notAFile(record.name)
    }
    let folder = snapshotFolder(forKey: record.key)
    removeSnapshot(of: record)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let copy = folder.appendingPathComponent(record.name)
    do {
      try fm.copyItem(at: source, to: copy)
    } catch {
      removeSnapshot(of: record)
      // Saved or replaced by the app at that moment: not a failure.
      if RemoteEditStore.stamp(of: source) != before { throw Failure.stillChanging(record.name) }
      throw error
    }
    // A save that landed during the copy, or a link swapped in for the file.
    guard RemoteEditStore.stamp(of: source) == before,
      RemoteEditStore.stamp(of: copy)?.size == before.size
    else {
      removeSnapshot(of: record)
      throw Failure.stillChanging(record.name)
    }
    return (copy, before)
  }

  func removeSnapshot(of record: Record) {
    Self.removeSnapshot(at: snapshotFolder(forKey: record.key))
  }

  private static func removeSnapshot(at folder: URL) {
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
      removeLocked(folder.appendingPathComponent(name))
    }
    try? FileManager.default.removeItem(at: folder)
  }

  /// The user can lock the file they edit (and a copy of it is locked too):
  /// a lock protects the content, which is not what is given up here.
  private static func removeLocked(_ file: URL) {
    lchflags(file.path, 0)
    unlink(file.path)
  }

  /// The record as it is now, when it is still the one `record` was read
  /// from. A question can stay open for hours: the file may have been
  /// opened from the archive anew meanwhile, and the old answer says
  /// nothing about that copy.
  private func isCurrent(_ record: Record) -> Bool {
    self.record(forKey: record.key) == record
  }

  /// The save with `stamp` is in the archive as `entry`, or safe in a file
  /// of its own (`entry` nil): the copy counts as unchanged from here.
  func settle(_ record: Record, at stamp: Stamp, entry: ArchiveEntryMark?) throws {
    guard isCurrent(record) else { return }
    var settled = record
    settled.baseline = stamp
    if let entry { settled.entry = entry }
    settled.differsFromEntry = entry == nil
    settled.declinedSave = nil
    try save(settled)
  }

  /// The user chose not to keep the save with `stamp`.
  func decline(_ record: Record, at stamp: Stamp) throws {
    guard isCurrent(record) else { return }
    var declined = record
    declined.declinedSave = stamp
    try save(declined)
  }

  // MARK: Cleanup

  /// A record outlives its unused copy by this long. The app the file was
  /// opened in may still hold it and save again: with the record, that save
  /// is a change to ask about; without one it would be a file nobody knows.
  static let recordKept: TimeInterval = 30 * 24 * 60 * 60

  /// When the copy was last opened from the archive or saved, whichever is later.
  private func lastUse(of record: Record, stamp: Stamp?) -> Date {
    let seconds = max(record.baseline.seconds, stamp?.seconds ?? 0)
    return max(record.opened, Date(timeIntervalSince1970: TimeInterval(seconds)))
  }

  /// Launch-time cleanup. A copy nobody used for `age` is removed when it
  /// holds nothing to lose: it is unchanged, or as it was when the user
  /// chose not to keep its changes. Its record and folder go after `recordKept`. A changed
  /// copy without an answer stays however old it is. Whatever else a folder
  /// holds (an export an app saved beside the copy) is the user's: such a
  /// folder is left where it is, and so is a folder no record names.
  func sweep(olderThan age: TimeInterval = TemporaryFolders.maxAge, now: Date = Date()) {
    let fm = FileManager.default
    var kept: Set<String> = []
    for record in records() {
      let state = state(of: record)
      var stamp: Stamp?
      if case .changed(let found) = state {
        // Changes nobody answered about: the only place they exist.
        guard record.isDeclined(found) else {
          kept.insert(record.key)
          continue
        }
        stamp = found
      }
      let idle = now.timeIntervalSince(lastUse(of: record, stamp: stamp))
      let isGone = idle > age && removeSettledCopy(of: record, state: state)
      if isGone, idle > Self.recordKept {
        retire(record)
      } else {
        kept.insert(record.key)
      }
    }
    let entries =
      (try? fm.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    for entry in entries {
      let key = entry.deletingPathExtension().lastPathComponent
      switch entry.pathExtension {
      // No update runs at launch: a snapshot here was left by a run that ended.
      case Self.snapshotExtension: Self.removeSnapshot(at: entry)
      // A record this version cannot read may still stand for someone's file.
      case Self.recordExtension:
        if !kept.contains(key), !holdsFiles(key) { try? fm.removeItem(at: entry) }
      default: break
      }
    }
  }

  private func holdsFiles(_ key: String) -> Bool {
    let names = try? FileManager.default.contentsOfDirectory(atPath: folder(forKey: key).path)
    return names?.contains { $0 != Self.folderViewFile } ?? false
  }

  /// The record goes, and the folder when nothing but the system's own
  /// file is left in it (`rmdir` refuses a folder that holds anything).
  private func retire(_ record: Record) {
    let folder = folder(forKey: record.key)
    unlink(folder.appendingPathComponent(Self.folderViewFile).path)
    rmdir(folder.path)
    try? FileManager.default.removeItem(at: recordURL(forKey: record.key))
    removeSnapshot(of: record)
  }
}
