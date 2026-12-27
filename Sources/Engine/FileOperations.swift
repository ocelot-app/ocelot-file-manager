import Foundation

public struct TrashRecord: Hashable, Sendable {
  public let original: URL
  public let trashed: URL
  /// The entry as it went into the Trash: Undo brings back only that one.
  /// The Trash may have been emptied since and another item trashed under
  /// the same name, and Undo must not put that one in the first one's place.
  public let fingerprint: FSIdentity.Fingerprint?
  public init(original: URL, trashed: URL, fingerprint: FSIdentity.Fingerprint? = nil) {
    self.original = original
    self.trashed = trashed
    self.fingerprint = fingerprint
  }
}

/// An item an operation created, as it was when the operation finished.
/// Undo trashes it only while the entry at that path is still that item:
/// anything else under its name is someone else's work.
public struct CreatedRecord: Hashable, Sendable {
  public let url: URL
  public let fingerprint: FSIdentity.Fingerprint?
  /// Made from nothing (a new folder, a new document, a link): Undo deletes
  /// it outright while it is still as made, since it holds nothing the user
  /// could miss. A copy, an archive or an extraction never is: the original
  /// may be gone since, and then it is the only one left.
  public let isDisposable: Bool
  public init(url: URL, fingerprint: FSIdentity.Fingerprint?, isDisposable: Bool = false) {
    self.url = url
    self.fingerprint = fingerprint
    self.isDisposable = isDisposable
  }
  /// The item at `url` now. The URL is kept as given: `standardizedFileURL`
  /// rewrites a path differently while the item exists and after it is gone
  /// (`/private/var` → `/var`), so a record must never depend on it.
  public static func of(_ url: URL) -> CreatedRecord {
    CreatedRecord(url: url, fingerprint: FSIdentity.Fingerprint.of(url))
  }

  /// `of`, for an item made from nothing (`isDisposable`).
  public static func disposable(_ url: URL) -> CreatedRecord {
    CreatedRecord(url: url, fingerprint: FSIdentity.Fingerprint.of(url), isDisposable: true)
  }

  /// Disposable and still as made: a folder holding nothing but the system's
  /// bookkeeping files, a file or link with the same size and date. One
  /// listing of the folder itself, never a walk.
  func isUntouched() -> Bool {
    guard isDisposable, url.isFileURL, let fingerprint,
      let current = FSIdentity.Fingerprint.of(url), fingerprint.matches(current)
    else { return false }
    guard fingerprint.isDirectory else { return true }
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
      return false
    }
    return names.allSatisfy(OperationEngine.shellNoise.contains)
  }
}

public struct MoveRecord: Hashable, Sendable {
  public let from: URL
  public let to: URL
  /// The entry the move put at `to`: Undo moves it back only while it is
  /// still that entry, never a newcomer under the same name. Nil on servers.
  public let fingerprint: FSIdentity.Fingerprint?
  public init(from: URL, to: URL, fingerprint: FSIdentity.Fingerprint? = nil) {
    self.from = from
    self.to = to
    self.fingerprint = fingerprint
  }

  /// A local move, with the entry it left at `to`.
  public static func of(from: URL, to: URL) -> MoveRecord {
    MoveRecord(from: from, to: to, fingerprint: FSIdentity.Fingerprint.of(to))
  }
}

public enum FileOperationError: Error, Equatable, Sendable {
  case invalidName(String)
  case destinationExists(URL)
  /// `trashItem` is unsupported on this volume — the UI may offer permanent deletion.
  case noTrashOnVolume(URL)
  /// `items` are on volumes without a Trash and were left as they were;
  /// `done` went to the Trash. The UI may offer to delete `items` permanently.
  case untrashable(done: [TrashRecord], items: [URL])
  /// Some items were processed before `failed` threw; `done` lets the caller record undo.
  case partialTrash(done: [TrashRecord], failed: URL, reason: String)
  case partialCopy(created: [URL], failed: URL, reason: String)
  case partialMove(moved: [MoveRecord], failed: URL, reason: String)
  /// Moving a folder into itself or one of its descendants.
  case destinationInsideSource(URL)
  /// A Trash folder itself (`TrashFolders`): never deleted, moved or renamed.
  case trashFolder(URL)
  /// A volume's root or a folder the system or the account needs
  /// (`EssentialFolders`): never deleted, moved or renamed.
  case essentialFolder(URL, EssentialFolders.Kind)
}

/// Rename and move on a remote server, so Undo can reverse them
/// like local ones. Synchronous and bounded (the server call has a timeout);
/// called off the main actor like every FileOperations method.
public protocol RemoteFileOperations: Sendable {
  func rename(_ url: URL, to name: String) throws -> URL
  func moveItem(_ url: URL, into dir: URL, preferredName: String?) throws -> URL
}

/// Local-volume mutations. Every call is synchronous and blocking — callers run
/// it from an async context (provider / undo), never from the main thread.
public struct FileOperations: Sendable {
  private var fm: FileManager { FileManager.default }
  /// Where default apps are read and written; nil: such ops cannot be undone here.
  public let defaultApps: (any DefaultAppStore)?
  /// Renames and moves on remote servers; nil: such ops cannot be undone here.
  public let remote: (any RemoteFileOperations)?
  /// Where a move back to another volume reports while it copies; nil: it
  /// copies without a bar (tests, the command-line tool).
  public var transfer: TransferHooks?
  /// Whether `item` moves into `folder` with a rename. Tests swap it: they
  /// have one volume only.
  var isSameVolume: @Sendable (_ item: URL, _ folder: URL) -> Bool = { item, folder in
    FSIdentity.sameVolume(item, folder)
  }

  public init(defaultApps: (any DefaultAppStore)? = nil, remote: (any RemoteFileOperations)? = nil)
  {
    self.defaultApps = defaultApps
    self.remote = remote
  }

  private static let noRemote = FileSystemError.unsupported(
    String(localized: "This cannot be undone on a server."))

  // MARK: Rename

  /// Same name → no-op, including the same letters in another Unicode form
  /// (NFC "é" vs NFD "e\u{301}"): they are one name to the user and to APFS
  /// lookups. Case-only rename on case-insensitive volumes is allowed
  /// (destination "exists" but is the same file). Any other existing destination throws.
  public func rename(_ url: URL, to name: String) throws -> URL {
    try Self.validate(name: name)
    if RemoteURL.isRemote(url) {
      guard let remote else { throw Self.noRemote }
      return try remote.rename(url, to: name)
    }
    try EssentialFolders.refuse([url])
    // The caller's spelling stays in what is returned (it lands in records):
    // `standardizedFileURL` would drop `/private` only while the item exists.
    let source = url
    if name == source.lastPathComponent { return source }
    let destination = source.deletingLastPathComponent().appendingPathComponent(name)
    if FSIdentity.exists(destination) {
      guard FSIdentity.isSameFile(source, destination) else {
        throw FileOperationError.destinationExists(destination)
      }
      try caseOnlyRename(source, to: destination)
      return destination
    }
    try fm.moveItem(at: source, to: destination)
    return destination
  }

  /// `moveItem` refuses case-only renames on APFS; POSIX rename(2) does
  /// them in one step on every file system a Mac writes to (APFS, HFS+,
  /// exFAT, FAT), so there is no two-step way round to fall back on.
  private func caseOnlyRename(_ source: URL, to destination: URL) throws {
    guard Foundation.rename(source.path, destination.path) != 0 else { return }
    let code = errno
    throw NSError(
      domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: source.path])
  }

  static func validate(name: String) throws {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    // A NUL ends the name for the system: the item would get another name
    // than the one typed.
    guard !trimmed.isEmpty, name == trimmed, !name.contains("/"), !name.contains("\0"),
      name != ".", name != ".."
    else { throw FileOperationError.invalidName(name) }
  }

  // MARK: Trash / delete

  /// An item on a volume without a Trash does not stop the others: it is
  /// left alone and named in `untrashable`, never deleted here.
  public func trash(_ urls: [URL]) throws -> [TrashRecord] {
    try EssentialFolders.refuse(urls)
    var done: [TrashRecord] = []
    var untrashable: [URL] = []
    for url in urls {
      do {
        let original = Self.spelledOnDisk(url)
        guard let trashed = try trashOne(url) else {
          throw FileOperationError.partialTrash(
            done: done, failed: url,
            reason: String(localized: "The Trash returned no location."))
        }
        done.append(
          TrashRecord(
            original: original, trashed: trashed.standardizedFileURL,
            fingerprint: FSIdentity.Fingerprint.of(trashed)))
      } catch let error as FileOperationError {
        throw error
      } catch {
        if Self.isNoTrashError(error) {
          untrashable.append(url)
          continue
        }
        throw FileOperationError.partialTrash(
          done: done, failed: url,
          reason: Self.reason((error as NSError).localizedDescription, untrashable: untrashable))
      }
    }
    guard untrashable.isEmpty else {
      throw FileOperationError.untrashable(done: done, items: untrashable)
    }
    return done
  }

  /// A failure stops the run; the items passed over before it, on a volume
  /// without a Trash, must still be named, or the user never hears of them.
  private static func reason(_ reason: String, untrashable: [URL]) -> String {
    guard !untrashable.isEmpty else { return reason }
    let names = untrashable.map { "“\(NameDirection.isolated($0.lastPathComponent))”" }
      .joined(separator: ", ")
    return String(localized: "\(reason) Also left in place, on a volume without a Trash: \(names).")
  }

  /// Where the item went, nil when the Trash named no location.
  private func trashOne(_ url: URL) throws -> URL? {
    switch Self.trashLocation {
    case .system:
      var resulting: NSURL?
      try fm.trashItem(at: url, resultingItemURL: &resulting)
      return resulting as URL?
    case .folder(let folder):
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      return try moveItem(url, into: folder)
    case .folderRefusing(let folder, let refused):
      guard !refused.contains(url.path) else { throw CocoaError(.featureUnsupported) }
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      return try moveItem(url, into: folder)
    case .folderFull(let folder, let refused):
      guard !refused.contains(url.path) else { throw CocoaError(.fileWriteOutOfSpace) }
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      return try moveItem(url, into: folder)
    }
  }

  /// The entry under the name the volume spells it: a case-insensitive
  /// volume finds `README.txt` for `readme.txt`, and Undo must bring the
  /// item back under its own spelling, not the one the lookup used. The
  /// rest of the path stays as given (see `CreatedRecord.of`).
  static func spelledOnDisk(_ url: URL) -> URL {
    guard let name = (try? url.resourceValues(forKeys: [.nameKey]))?.name,
      name != url.lastPathComponent
    else { return url }
    return url.deletingLastPathComponent()
      .appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
  }

  static func isNoTrashError(_ error: Error) -> Bool {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && ns.code == NSFeatureUnsupportedError { return true }
    if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(ENOTSUP) || ns.code == Int(EXDEV)) {
      return true
    }
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== ns {
      return isNoTrashError(underlying)
    }
    return false
  }

  /// Nothing is deleted when any entry among `urls`, or inside them, may
  /// not be removed (`DeletionPreflight`).
  public func deletePermanently(_ urls: [URL]) throws {
    try EssentialFolders.refuse(urls)
    try DeletionPreflight.check(urls)
    // A folder takes along an item of the list that lies inside it: a
    // second pass over that item would only find it gone and stop the rest.
    for url in FSIdentity.outermost(urls) { try fm.removeItem(at: url) }
  }

  // MARK: Create / move

  public func createFolder(in dir: URL, name: String = String(localized: "untitled folder")) throws
    -> URL
  {
    try Self.validate(name: name)
    let wanted = dir.appendingPathComponent(name, isDirectory: true)
    let target = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: true) {
      FSIdentity.exists($0)
    }
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    return target
  }

  /// A new file named `name` (KeepBoth-numbered when taken) holding `contents`.
  /// The write refuses to replace anything, so a file that appears between the
  /// name check and the write is never overwritten.
  public func createFile(in dir: URL, name: String, contents: Data) throws -> URL {
    try Self.validate(name: name)
    let wanted = dir.appendingPathComponent(name, isDirectory: false)
    let target = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: false) {
      FSIdentity.exists($0)
    }
    try contents.write(to: target, options: .withoutOverwriting)
    return target
  }

  // MARK: Copy / move (simple path: a name clash is kept both; the conflict sheet is OperationEngine's)

  /// Copies each source into `dir`. Copying an item into its own folder yields
  /// "name 2". Returns the created URLs, in order.
  public func copy(_ sources: [URL], into dir: URL) throws -> [URL] {
    var created: [URL] = []
    for source in sources {
      do {
        if FSIdentity.isDescendant(dir, of: source) {
          throw FileOperationError.destinationInsideSource(source)
        }
        let isDir = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let wanted = dir.appendingPathComponent(source.lastPathComponent)
        let target = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: isDir) {
          FSIdentity.exists($0)
        }
        try fm.copyItem(at: source, to: target)
        created.append(target)
      } catch let error as FileOperationError {
        throw FileOperationError.partialCopy(
          created: created, failed: source, reason: Self.reason(for: error))
      } catch {
        throw FileOperationError.partialCopy(
          created: created, failed: source,
          reason: (error as NSError).localizedDescription)
      }
    }
    return created
  }

  /// Moves each source into `dir`. Same folder → skipped (no-op, not an error);
  /// into itself/descendant → rejected; name collision → keep-both.
  /// Cross-volume moves go through `moveItem` (copy + delete) without progress;
  /// transfers the user starts go through OperationEngine, which reports it.
  public func move(_ sources: [URL], into dir: URL) throws -> [MoveRecord] {
    try EssentialFolders.refuse(sources)
    var moved: [MoveRecord] = []
    for source in sources {
      do {
        if FSIdentity.isSameFile(source.deletingLastPathComponent(), dir) { continue }
        if FSIdentity.isDescendant(dir, of: source) {
          throw FileOperationError.destinationInsideSource(source)
        }
        let target = try moveItem(source, into: dir)
        moved.append(MoveRecord.of(from: source, to: target))
      } catch let error as FileOperationError {
        throw FileOperationError.partialMove(
          moved: moved, failed: source, reason: Self.reason(for: error))
      } catch {
        throw FileOperationError.partialMove(
          moved: moved, failed: source,
          reason: (error as NSError).localizedDescription)
      }
    }
    return moved
  }

  static func reason(for error: FileOperationError) -> String {
    switch error {
    case .destinationInsideSource:
      return String(localized: "The destination is inside the item being moved.")
    case .destinationExists(let url):
      return String(localized: "“\(NameDirection.isolated(url.lastPathComponent))” already exists.")
    case .invalidName(let name):
      return String(localized: "“\(NameDirection.isolated(name))” is not a valid name.")
    case .noTrashOnVolume, .untrashable:
      return String(localized: "Here it can only be deleted immediately.")
    // The Trash is a folder macOS needs like any other: one message for all.
    case .trashFolder(let url), .essentialFolder(let url, .system):
      return String(
        localized:
          "“\(NameDirection.isolated(url.lastPathComponent))” can’t be modified or deleted because it’s required by macOS."
      )
    case .essentialFolder(let url, .volume):
      return String(
        localized:
          "“\(NameDirection.isolated(url.lastPathComponent))” is a whole disk: what is on it can be deleted, the disk itself can’t."
      )
    case .partialTrash(_, _, let reason), .partialCopy(_, _, let reason),
      .partialMove(_, _, let reason):
      return reason
    }
  }

  // MARK: Permissions

  /// Undo of a permission change: the item's previous mode, flags, extension bit and ACL.
  public func restorePermissions(_ snapshot: PermissionSnapshot, at url: URL) throws {
    try PermissionService().restore(snapshot, at: url)
  }

  /// Moves one item into `dir`, keeping its name; on collision picks a keep-both name.
  /// Used by undo (restore from Trash, reverse a move). Returns the final URL.
  /// To another volume it is a move as the engine makes one (a copy with
  /// progress and Cancel, then the original removed entry by entry), never
  /// FileManager's, which removes the original whole once copied.
  public func moveItem(_ url: URL, into dir: URL, preferredName: String? = nil) throws -> URL {
    if RemoteURL.isRemote(url) || RemoteURL.isRemote(dir) {
      guard let remote else { throw Self.noRemote }
      return try remote.moveItem(url, into: dir, preferredName: preferredName)
    }
    let name = preferredName ?? url.lastPathComponent
    let wanted = dir.appendingPathComponent(name)
    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    let target = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: isDir) {
      FSIdentity.exists($0)
    }
    if !isSameVolume(url, dir) {
      try OperationEngine().moveBack(url, to: target, hooks: transfer)
      return target
    }
    try fm.moveItem(at: url, to: target)
    return target
  }
}

/// How a move back to another volume reports while it runs.
public struct TransferHooks: Sendable {
  public var progress: @Sendable (OperationProgress) -> Void
  /// What the user should hear although the item came back: parts that
  /// changed meanwhile, or could not be removed, stay on the other volume.
  public var note: @Sendable (Rejection) -> Void

  public init(
    progress: @escaping @Sendable (OperationProgress) -> Void,
    note: @escaping @Sendable (Rejection) -> Void
  ) {
    self.progress = progress
    self.note = note
  }

  /// One bar for several items: each one's counts after the `done` before it.
  func offset(by done: Int, total: Int) -> TransferHooks {
    let progress = self.progress
    return TransferHooks(
      progress: { update in
        var shifted = OperationProgress(
          done: done + update.done, total: total, currentName: update.currentName)
        shifted.fileBytesDone = update.fileBytesDone
        shifted.fileBytes = update.fileBytes
        progress(shifted)
      }, note: note)
  }
}
