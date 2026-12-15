import Foundation

/// The hidden items an operation builds beside its target (a package or a big
/// file being copied, Compress's staging folder and its archive in progress)
/// are written down here before they exist and crossed out once they are
/// gone. A crash or a force-quit leaves them where no listing shows them; the
/// next launch removes them (`sweep`). Each one is only ever a partial copy
/// of something still in place, so removing it loses nothing.
public enum StagingLedger {
  /// One note: the item and the process that made it.
  struct Entry: Codable, Equatable {
    let path: String
    let pid: Int32
  }

  /// A note about one item, crossed out by `close` once the item is gone
  /// (renamed into place or removed); one that could not be removed stays noted.
  struct Note: Sendable {
    let file: URL?
    let item: URL
    func close() {
      guard let file, !FSIdentity.exists(item) else { return }
      try? FileManager.default.removeItem(at: file)
    }
  }

  /// A note whose folder is gone (an unplugged disk), or whose item cannot be
  /// removed, is kept this long, so the item is removed when the disk comes
  /// back, and then forgotten.
  static let keptWhileAbsent: TimeInterval = 30 * 24 * 60 * 60

  /// Where the notes live. The app sets it once at launch; nil (tests, the
  /// command-line tool) keeps no notes. Lock-protected: operations run on
  /// background tasks.
  public static var folder: URL? {
    get {
      folderLock.lock()
      defer { folderLock.unlock() }
      return currentFolder
    }
    set {
      folderLock.lock()
      currentFolder = newValue
      folderLock.unlock()
    }
  }
  private static let folderLock = NSLock()
  // Guarded by `folderLock`.
  nonisolated(unsafe) private static var currentFolder: URL?

  /// The default place: the app's data folder, which no plugin can write.
  public static var defaultFolder: URL {
    PersistenceService.dataFolderURL.appendingPathComponent("Staging", isDirectory: true)
  }

  /// A hidden name only Ocelot makes: `.ocelot-<UUID>.partial`.
  static func stagingName() -> String { ".ocelot-\(UUID().uuidString).partial" }

  static func isStagingName(_ name: String) -> Bool {
    guard name.hasPrefix(".ocelot-"), name.hasSuffix(".partial") else { return false }
    let middle = name.dropFirst(".ocelot-".count).dropLast(".partial".count)
    return UUID(uuidString: String(middle)) != nil
  }

  /// Notes `item` before it is created. Without a folder, or when the note
  /// cannot be written, the work goes on unnoted: a missing note only means
  /// a crash leftover stays, never that the operation fails.
  static func note(_ item: URL) -> Note {
    guard let folder else { return Note(file: nil, item: item) }
    let file = folder.appendingPathComponent(UUID().uuidString + ".json")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      // Atomic: a sweep of another copy of the app never reads it half written.
      try JSONEncoder().encode(Entry(path: item.path, pid: getpid())).write(
        to: file, options: .atomic)
      return Note(file: file, item: item)
    } catch {
      return Note(file: nil, item: item)
    }
  }

  /// Removes what earlier runs left behind and the notes about it. A note of
  /// a process still running (a second copy of the app) is left alone, and
  /// an item on a network share is touched only when the share answers.
  public static func sweep(now: Date = Date()) async {
    guard let folder,
      let files = try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
    else { return }
    for file in files where file.pathExtension == "json" {
      guard let data = try? Data(contentsOf: file),
        let entry = try? JSONDecoder().decode(Entry.self, from: data)
      else {
        try? FileManager.default.removeItem(at: file)  // torn or foreign: nothing to act on
        continue
      }
      if isRunning(entry.pid) { continue }
      let item = URL(fileURLWithPath: entry.path)
      let parent = item.deletingLastPathComponent()
      if MountTable.shared.isNetwork(item), !(await Reachability.check(parent)) { continue }
      if settle(item, noteAge: age(of: file, now: now)) {
        try? FileManager.default.removeItem(at: file)
      }
    }
  }

  /// True when the note is done with: its item removed or already gone, or
  /// the note so old that trying again each launch would be for nothing.
  private static func settle(_ item: URL, noteAge: TimeInterval) -> Bool {
    guard isStagingName(item.lastPathComponent) else { return true }  // never ours
    if FSIdentity.exists(item) {
      return (try? FileManager.default.removeItem(at: item)) != nil || noteAge > keptWhileAbsent
    }
    let parentThere = FSIdentity.exists(item.deletingLastPathComponent())
    return parentThere || noteAge > keptWhileAbsent
  }

  private static func age(of file: URL, now: Date) -> TimeInterval {
    let modified =
      (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
      .contentModificationDate ?? now
    return now.timeIntervalSince(modified)
  }

  /// `kill(pid, 0)` asks without sending anything; EPERM means a process of
  /// another user holds that number, which is not ours either way.
  private static func isRunning(_ pid: Int32) -> Bool {
    pid == getpid() || kill(pid, 0) == 0
  }
}
