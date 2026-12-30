import Foundation

/// Copies one file (or symlink) with `copyfile(3)`, which FileManager's
/// `copyItem` also uses, but with its status callback: the bytes written so
/// far reach `progress`, and Cancel stops inside the file instead of after it.
/// A clone on the same APFS volume finishes at once and reports nothing.
/// Packages and folders are not for this: the caller walks folders itself.
public struct FileCopier: Sendable {
  /// The bar moves smoothly at five updates a second; every 1 MB block
  /// `copyfile` writes would flood the main actor with hops for nothing.
  public static let defaultReportInterval: Duration = .milliseconds(200)

  /// Off only in tests: they need the data path, which a clone skips.
  let clones: Bool
  /// Tests report every block; their files copy faster than one interval.
  let reportInterval: Duration
  /// Claimed on Cancel for a copy that runs on a thread of its own
  /// (FileCopier+Network), which has no task to cancel.
  let stop: OneShotGate?

  public init() { self.init(clones: true, reportInterval: Self.defaultReportInterval) }

  init(clones: Bool, reportInterval: Duration, stop: OneShotGate? = nil) {
    self.clones = clones
    self.reportInterval = reportInterval
    self.stop = stop
  }

  /// Clone where the volume can (instant on APFS), else copy data, ACLs,
  /// metadata and extended attributes; a link is copied as a link, and an
  /// existing target is never written over. Holes stay holes: a sparse disk
  /// image of 64 GB that uses 2 must not need 64 on the other disk.
  private static let cloneFlags = copyfile_flags_t(COPYFILE_CLONE | COPYFILE_DATA_SPARSE)
  /// The same without the clone: what a copy to another volume does.
  private static let dataFlags = copyfile_flags_t(
    COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC | COPYFILE_DATA_SPARSE)

  /// A file at least this big is written under a hidden name and renamed
  /// into place when complete: a crash or a force-quit must not leave a
  /// cut-short copy under the real name, where it looks whole. A smaller one
  /// is written in a block or two, and the extra rename would cost a round
  /// trip per file on a network share.
  static let stagedCopyMinimumBytes: Int64 = 1 << 20

  /// Throws `CancellationError` when the task was cancelled mid-file. A
  /// quit copy removes its own partial target; nothing else is ever removed
  /// here, since what stands at the target after a failure may be another
  /// app's item that appeared after the scan. `size` is the file's expected
  /// length, which decides whether the copy is staged.
  func copy(
    _ source: URL, to target: URL, size: Int64,
    progress: @escaping @Sendable (_ bytesCopied: Int64) -> Void
  ) throws {
    guard Self.involvesNetwork(source, target) else {
      return try copyHere(source, to: target, size: size, progress: progress)
    }
    try runAbandoningOnCancel { worker in
      try worker.copyHere(source, to: target, size: size, progress: progress)
    }
  }

  private func copyHere(
    _ source: URL, to target: URL, size: Int64,
    progress: @escaping @Sendable (_ bytesCopied: Int64) -> Void
  ) throws {
    guard size >= Self.stagedCopyMinimumBytes, !Self.isLocked(source),
      !Self.isWriteOnly(target.deletingLastPathComponent())
    else {
      return try copyData(source, to: target, namedAs: target, progress: progress)
    }
    // Refused at once, as the copy straight to the name would be, not after the bytes.
    guard !FSIdentity.exists(target) else {
      throw Self.error(for: EEXIST, source: source, target: target)
    }
    let staging = target.deletingLastPathComponent().appendingPathComponent(
      StagingLedger.stagingName())
    let note = StagingLedger.note(staging)
    defer { note.close() }
    do {
      try copyData(source, to: staging, namedAs: target, progress: progress)
    } catch {
      // copyfile removes what it could not finish, but not on every file
      // system: a full exFAT volume keeps an empty file.
      try? FileManager.default.removeItem(at: staging)
      throw error
    }
    let code = Self.placeExclusively(staging, at: target)
    guard code != 0 else { return }
    try? FileManager.default.removeItem(at: staging)  // this copy's own, by its unique name
    if code == EEXIST { throw Self.error(for: EEXIST, source: source, target: target) }
    // A folder that takes new files but no renames (a drop box on a share,
    // an ACL that denies it): the copy goes straight to its name, as before.
    try copyData(source, to: target, namedAs: target, progress: progress)
  }

  /// A locked or append-only file passes its flag to the copy, and such a
  /// copy can be neither renamed into place nor removed: it is copied
  /// straight to its name.
  static func isLocked(_ url: URL) -> Bool {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { return false }
    let flags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
    return status.st_flags & flags != 0
  }

  /// A folder that takes new items but cannot be read (a drop box): a
  /// staging item there could be neither checked nor removed if the rename
  /// failed, so the copy goes straight to its name.
  static func isWriteOnly(_ folder: URL) -> Bool {
    access(folder.path, R_OK) != 0 && access(folder.path, W_OK | X_OK) == 0
  }

  /// Errors name `target`, never a hidden staging name the user never saw.
  private func copyData(
    _ source: URL, to destination: URL, namedAs target: URL,
    progress: @escaping (Int64) -> Void
  ) throws {
    let context = CopyContext(progress: progress, interval: reportInterval, stop: stop)
    guard let state = copyfile_state_alloc() else { throw Self.posixError(ENOMEM, source) }
    defer { copyfile_state_free(state) }
    let callback: copyfile_callback_t = statusCallback
    copyfile_state_set(
      state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
    let result = withExtendedLifetime(context) {
      copyfile_state_set(
        state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
      return copyfile(
        source.path, destination.path, state, clones ? Self.cloneFlags : Self.dataFlags)
    }
    guard result != 0 else { return }
    let code = context.failure ?? errno
    if context.cancelled { throw CancellationError() }
    throw Self.error(for: code, source: source, target: target)
  }

  /// A folder's own attributes onto its copy, which is already filled: its
  /// tags, custom-icon flag and comments (extended attributes), ACL, mode,
  /// flags and dates. What is inside is not touched.
  func copyFolderAttributes(_ source: URL, to target: URL) throws {
    let flags = copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)
    guard copyfile(source.path, target.path, nil, flags) != 0 else { return }
    throw Self.posixError(errno, target)
  }

  /// The messages FileManager gives for the failures a copy meets most.
  static func error(for code: Int32, source: URL, target: URL) -> Error {
    switch code {
    case ENOSPC, EDQUOT:
      return CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: target.path])
    case EEXIST:
      return CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
    case ENOENT:
      // The one that is not there: the item, or the folder it goes to.
      let missing = FSIdentity.exists(source) ? target.deletingLastPathComponent() : source
      return CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: missing.path])
    default:
      return posixError(code, source)
    }
  }

  static func posixError(_ code: Int32, _ url: URL) -> Error {
    NSError(
      domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
  }
}

/// What the C callback needs, reached through its context pointer. Used only
/// on the thread running `copyfile`, which calls back synchronously.
private final class CopyContext {
  let progress: (Int64) -> Void
  let interval: Duration
  let stop: OneShotGate?
  var lastReport = ContinuousClock.now
  var cancelled = false
  /// The errno of a failed step, read inside the callback before anything can clobber it.
  var failure: Int32?

  init(progress: @escaping (Int64) -> Void, interval: Duration, stop: OneShotGate?) {
    self.progress = progress
    self.interval = interval
    self.stop = stop
  }

  /// Every stage passes here. An error quits: Continue would make `copyfile`
  /// retry a write that fails each time (a full disk, an unplugged one)
  /// forever. Cancel quits too; a written block may be reported.
  func handle(what: Int32, stage: Int32, state: copyfile_state_t?) -> Int32 {
    if stage == COPYFILE_ERR {
      failure = failure ?? errno
      return COPYFILE_QUIT
    }
    if Task.isCancelled || stop?.isClaimed == true {
      cancelled = true
      return COPYFILE_QUIT
    }
    guard what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS else { return COPYFILE_CONTINUE }
    let now = ContinuousClock.now
    guard now - lastReport >= interval else { return COPYFILE_CONTINUE }
    lastReport = now
    var copied: off_t = 0
    if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
      progress(Int64(copied))
    }
    return COPYFILE_CONTINUE
  }
}

private func statusCallback(
  what: Int32, stage: Int32, state: copyfile_state_t?, source: UnsafePointer<CChar>?,
  target: UnsafePointer<CChar>?, context: UnsafeMutableRawPointer?
) -> Int32 {
  guard let context else { return COPYFILE_QUIT }  // set before every call: never happens
  return Unmanaged<CopyContext>.fromOpaque(context).takeUnretainedValue()
    .handle(what: what, stage: stage, state: state)
}
