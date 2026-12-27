import Foundation

/// Puts a changed file back into the archive it was opened from. The new
/// archive is built in a hidden folder beside the old one, checked, given
/// the old one's attributes, and renamed over it: one atomic step, before
/// which the old archive is untouched and after which the new one is whole.
/// A failure or a cancellation at any point leaves the old archive and
/// removes the hidden folder (a crash leaves the folder for
/// `StagingLedger.sweep`).
///
/// Blocking: call it off the main actor. It stops at the task's cancellation.
public struct ArchiveUpdater: Sendable {
  public struct Request: Sendable {
    public let archive: URL
    /// The entry's path as the index has it.
    public let entryPath: String
    /// What the entry was when the file was extracted from it.
    public let expected: ArchiveEntryMark
    /// The changed file; nobody may write to it while the update runs.
    public let file: URL

    public init(archive: URL, entryPath: String, expected: ArchiveEntryMark, file: URL) {
      self.archive = archive
      self.entryPath = entryPath
      self.expected = expected
      self.file = file
    }
  }

  struct Plan {
    let archive: URL
    let format: ArchiveFormat
    let entry: ArchiveEntry
    let fingerprint: FSIdentity.Fingerprint
    /// What the update writes into the archive's folder, the changed file aside.
    let need: SpaceNeed
  }

  let space: VolumeSpace
  var zip = ZipUpdater()
  /// Runs once the new archive is built and checked, before the swap.
  /// Tests change the old archive or cancel the task here.
  var afterBuild: @Sendable () -> Void = {}

  public init(space: VolumeSpace = .system) { self.space = space }

  // MARK: Before writing

  /// Throws the reason when the archive cannot be updated with this entry.
  /// Reads the archive's listing; writes nothing.
  public func checkIsUpdatable(archive: URL, entryPath: String, expected: ArchiveEntryMark) throws {
    _ = try plan(archive: archive, entryPath: entryPath, expected: expected)
  }

  /// The entry when it already holds exactly the bytes of `file`: an app
  /// may save a file without a change, and an update may have ended before
  /// it was noted. Nil also when the archive or the entry cannot be read;
  /// the update then says why.
  public func entryHolding(_ file: URL, archive: URL, entryPath: String) throws
    -> ArchiveEntryMark?
  {
    guard let opened = try? ArchiveReaders.open(Self.realFile(archive)),
      let raw = try? opened.reader.readEntries(),
      let entry = ArchiveIndex(rawEntries: raw).entry(at: entryPath),
      !entry.isDirectory, !entry.isEncrypted, entry.size == FSIdentity.Fingerprint.of(file)?.size
    else { return nil }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OcelotFM-compare-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let extracted = folder.appendingPathComponent("entry")
    guard
      (try? opened.reader.extract(entry, to: extracted, password: nil, progress: { _ in })) != nil,
      (try? FileComparison.sameBytes(extracted, file)) == true
    else { return nil }
    return ArchiveEntryMark(entry)
  }

  func plan(archive: URL, entryPath: String, expected: ArchiveEntryMark) throws -> Plan {
    let real = try Self.realFile(archive)
    guard let fingerprint = FSIdentity.Fingerprint.of(real), !fingerprint.isDirectory else {
      throw ArchiveUpdateError.archiveMissing
    }
    guard access(real.deletingLastPathComponent().path, W_OK) == 0 else {
      throw ArchiveUpdateError.readOnlyFolder
    }
    // An access list can forbid the removal of a file that may be written,
    // and the last step takes the old file's place.
    guard access(real.path, W_OK) == 0, access(real.path, _DELETE_OK) == 0,
      !FileCopier.isLocked(real)
    else {
      throw ArchiveUpdateError.readOnlyArchive
    }
    let format: ArchiveFormat
    let index: ArchiveIndex
    do {
      let opened = try ArchiveReaders.open(real)
      format = opened.format
      // Said first: it is the reason that stays true.
      try Self.checkIsWritable(format, name: real.lastPathComponent)
      index = ArchiveIndex(rawEntries: try opened.reader.readEntries())
    } catch ArchiveReadError.encryptedUnsupported {
      throw ArchiveUpdateError.encrypted
    } catch ArchiveReadError.timedOut {
      throw ArchiveUpdateError.toolFailed("timed out")
    } catch is ArchiveReadError {
      // It no longer reads as the archive the file came from.
      throw ArchiveUpdateError.entryChanged
    }
    guard let entry = index.entry(at: entryPath), !entry.isDirectory,
      ArchiveEntryMark(entry).isSameEntry(as: expected)
    else { throw ArchiveUpdateError.entryChanged }
    guard !index.hasEncryptedEntries else { throw ArchiveUpdateError.encrypted }
    guard format != .zip || !Self.hasJarSignature(index) else { throw ArchiveUpdateError.signed }
    return Plan(
      archive: real, format: format, entry: entry, fingerprint: fingerprint,
      need: Self.need(format: format, archiveSize: fingerprint.size, index: index))
  }

  /// The archive itself, with every link on the way followed: the new file
  /// takes the place of the real one, and a link to it stays a link.
  static func realFile(_ archive: URL) throws -> URL {
    guard let resolved = realpath(archive.path, nil) else {
      throw ArchiveUpdateError.archiveMissing
    }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }

  /// Only formats whose other entries can be copied as they are. The
  /// system's tool can write 7z and cpio too, but it writes every entry
  /// anew and changes names on the way (an accented letter in another form,
  /// a leading "/" or "C:" gone), and its own listing does not show that.
  private static func checkIsWritable(_ format: ArchiveFormat, name: String) throws {
    switch format {
    case .zip, .tar, .tarGzip, .tarXz, .tarBzip2: return
    case .rar: throw ArchiveUpdateError.formatNotWritable("RAR")
    case .sevenZip: throw ArchiveUpdateError.formatNotWritable("7-Zip")
    case .other:
      throw ArchiveUpdateError.formatNotWritable(ArchiveFormat.displayName(forName: name))
    }
  }

  /// The new archive, and for a compressed tar the unpacked stream it is
  /// made from (bzip2 needs the old stream unpacked as well): a small
  /// archive can hold a very large stream.
  private static func need(format: ArchiveFormat, archiveSize: Int64, index: ArchiveIndex)
    -> SpaceNeed
  {
    let archive = SpaceNeed(bytes: archiveSize, items: 1)
    let streams: Int
    switch format {
    case .tarGzip, .tarXz: streams = 1
    case .tarBzip2: streams = 2
    case .zip, .tar, .sevenZip, .rar, .other: return archive
    }
    let files = SpaceNeed(
      bytes: ArchiveEntry.totalFileSize(of: index.entries), items: index.entries.count)
    return (0..<streams).reduce(archive) { total, _ in total + files }
  }

  /// A signature file of a signed jar: `META-INF/<name>.SF`.
  static func hasJarSignature(_ index: ArchiveIndex) -> Bool {
    (index.list("META-INF") ?? []).contains { entry in
      !entry.isDirectory && entry.name.lowercased().hasSuffix(".sf")
    }
  }

  // MARK: The update

  /// Name of the new archive inside the hidden folder.
  static let newArchiveName = "archive"

  /// Replaces the entry and returns what it is now, for the next update.
  /// `progress` hears the part done, 0…1 (never 1 before the end; a format
  /// written by the system's tool reports nothing).
  public func update(_ request: Request, progress: @escaping (Double) -> Void = { _ in }) throws
    -> ArchiveEntryMark
  {
    let plan = try plan(
      archive: request.archive, entryPath: request.entryPath, expected: request.expected)
    let folder = plan.archive.deletingLastPathComponent()
    let fileSize = (FSIdentity.Fingerprint.of(request.file)?.size).map { max($0, 0) } ?? 0
    let changed = SpaceNeed(bytes: fileSize, items: 1)
    // A zip's new entry is extracted once more for the check.
    let need = plan.need + changed + (plan.format == .zip ? changed : SpaceNeed(bytes: 0, items: 0))
    if let shortfall = SpaceCheck.shortfall(of: need, onVolumeOf: folder, space: space) {
      throw ArchiveUpdateError.noSpace(shortfall)
    }
    let staging = folder.appendingPathComponent(StagingLedger.stagingName(), isDirectory: true)
    let note = StagingLedger.note(staging)
    defer {
      Self.remove(staging)
      note.close()
    }
    do {
      try FileManager.default.createDirectory(
        at: staging, withIntermediateDirectories: false,
        // The new archive gets the old one's permissions at the end: until
        // then nobody else may look into a private one.
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw ArchiveUpdateError.readOnlyFolder
    }
    let new = staging.appendingPathComponent(Self.newArchiveName)
    // Each byte is written once and compared once.
    let meter = ProgressMeter(total: 2 * (plan.fingerprint.size + fileSize), report: progress)
    let mark: ArchiveEntryMark
    do {
      mark = try build(new, plan: plan, file: request.file, staging: staging, meter: meter)
    } catch {
      throw Self.refusal(for: error, need: need, folder: folder)
    }
    afterBuild()
    try Task.checkCancellation()
    try Self.carryAttributes(from: plan.archive, to: new)
    try Self.flush(new)
    // Last, so that nothing slow stands between the look and the swap.
    guard plan.fingerprint.stillMatches(plan.archive) else {
      throw ArchiveUpdateError.archiveChangedMeanwhile
    }
    guard rename(new.path, plan.archive.path) == 0 else {
      throw FileCopier.posixError(errno, plan.archive)
    }
    ArchiveIndexCache.shared.forget(plan.archive)
    return mark
  }

  /// The new archive takes the place of the only copy of everything in it:
  /// after a power cut the name must never lead to a file whose bytes were
  /// still on their way to the disk.
  private static func flush(_ file: URL) throws {
    let descriptor = open(file.path, O_RDONLY)
    guard descriptor >= 0 else { throw FileCopier.posixError(errno, file) }
    defer { close(descriptor) }
    // Servers and some disks do not know the full flush.
    guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
      throw FileCopier.posixError(errno, file)
    }
  }

  /// An access list copied from the old archive can forbid the removal of
  /// the new one when the swap did not happen.
  private static func remove(_ staging: URL) {
    let new = staging.appendingPathComponent(newArchiveName)
    if FSIdentity.exists(new), let empty = acl_init(1) {
      acl_set_file(new.path, ACL_TYPE_EXTENDED, empty)
      acl_free(UnsafeMutableRawPointer(empty))
      chflags(new.path, 0)
    }
    try? FileManager.default.removeItem(at: staging)
  }

  private func build(
    _ new: URL, plan: Plan, file: URL, staging: URL, meter: ProgressMeter
  ) throws -> ArchiveEntryMark {
    let modified = FSIdentity.Fingerprint.of(file)?.modified ?? Date()
    guard plan.format == .zip else {
      return try rewriteTar(
        new, plan: plan, file: file, modified: modified, staging: staging, meter: meter)
    }
    let outcome = try zip.rewrite(
      plan.archive, replacing: plan.entry, with: file, modified: modified, to: new,
      progress: meter.add)
    try ZipUpdater.check(
      new, against: plan.archive, outcome: outcome, file: file, scratch: staging,
      progress: meter.add)
    let index = ArchiveIndex(rawEntries: try ZipReader(fileURL: new).readEntries())
    guard let entry = index.entry(at: plan.entry.path) else {
      throw ArchiveUpdateError.checkFailed("new entry")
    }
    return ArchiveEntryMark(entry)
  }

  /// The new entry as the reader of a format that the system tool lists
  /// gives it. That reader takes the date from the tool's list, not from
  /// the archive's own fields, and the record must hold exactly what the
  /// next look at the archive compares with: a mark worked out another
  /// way can differ in the fraction of a second, and the next save would
  /// be refused as "the archive was changed".
  static func markAsListed(_ path: String, in archive: URL) throws -> ArchiveEntryMark {
    let entries = try ProcessArchiveReader(fileURL: archive).readEntries()
    guard let entry = ArchiveIndex(rawEntries: entries).entry(at: path) else {
      throw ArchiveUpdateError.checkFailed("new entry")
    }
    return ArchiveEntryMark(entry)
  }

  /// What a failure while building means for the user: a full disk is
  /// "no space", a structure the readers refuse is "cannot write"; the
  /// rest is reported as it is.
  private static func refusal(for error: Error, need: SpaceNeed, folder: URL) -> Error {
    if error is ArchiveUpdateError || error is CancellationError { return error }
    if let read = error as? ArchiveReadError { return ArchiveUpdateError.unsupported("\(read)") }
    let nsError = error as NSError
    let isFull =
      (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC))
      || (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError)
      || (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(ENOSPC)
    guard isFull else { return error }
    return ArchiveUpdateError.noSpace(
      SpaceShortfall(
        volumeName: (try? folder.resourceValues(forKeys: [.volumeNameKey]))?.volumeName,
        needed: need.onDisk, available: SpaceCheck.available(at: folder) ?? 0))
  }

  // MARK: Saving beside

  /// Copies the changed file into `folder` under the entry's name, or the
  /// next free "name 2" when that is taken; never over an existing item.
  public static func saveCopy(of file: URL, named name: String, in folder: URL) throws -> URL {
    let wanted = folder.appendingPathComponent(name)
    var skipped = Set<String>()
    for _ in 0..<maxNameAttempts {
      let target = KeepBothNamer.uniqueURL(for: wanted, in: folder, isDirectory: false) {
        skipped.contains($0.lastPathComponent) || FSIdentity.exists($0)
      }
      do {
        // Refuses a name that was taken meanwhile.
        try FileManager.default.copyItem(at: file, to: target)
        return target
      } catch CocoaError.fileWriteFileExists {
        skipped.insert(target.lastPathComponent)
      }
    }
    throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: wanted.path])
  }

  /// Each attempt lost a race for a name; this many in a row is not a race.
  private static let maxNameAttempts = 100
}

/// Adds up the bytes the writers report and tells the part done.
final class ProgressMeter {
  private let total: Int64
  private let report: (Double) -> Void
  private var done: Int64 = 0

  init(total: Int64, report: @escaping (Double) -> Void) {
    self.total = total
    self.report = report
  }

  /// Never 1: the last steps (attributes, the rename) follow the last byte.
  private static let ceiling = 0.99

  func add(_ bytes: Int64) {
    done += bytes
    guard total > 0 else { return }
    report(min(Self.ceiling, Double(done) / Double(total)))
  }
}
