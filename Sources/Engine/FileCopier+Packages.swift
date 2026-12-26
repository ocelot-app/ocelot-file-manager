import Foundation

/// A package (`.app`, a photo library, a virtual machine) copied to another
/// volume: `copyfile(3)` walks it with the same callback, so its bytes move
/// the bar and Cancel stops inside it. On one volume FileManager clones it
/// at once, and that stays as it was.
///
/// Recursive `copyfile` guards less than a single file's copy does, which
/// decides the shape of this code:
/// - an existing target is not refused but copied INTO (as `cp` does), so
///   the tree is built under a fresh hidden name beside the target and
///   renamed into place only if nothing took that name meanwhile;
/// - an inner file that fails is skipped unless the callback says Quit, and
///   then the call may still return success: the callback records the
///   failure and the result is read from it, never from the return value.
extension FileCopier {
  /// What the walk before a package copy found.
  struct PackageSurvey: Equatable {
    /// The sum of its files, for the bar's total.
    var bytes: Int64 = 0
    /// A folder its owner may not write, or a locked item: recursive
    /// `copyfile` creates such a folder with its final mode and then cannot
    /// fill it, and a locked copy cannot be removed after a failure. Such a
    /// package copies as before, whole through FileManager, without a bar.
    var needsPlainCopy = false
    /// A pipe, a socket or a device inside: the tree copy passes over it,
    /// the plain copy fails on it halfway.
    var firstSpecialFile: URL?
  }

  /// Throws `CancellationError` on Cancel; nothing of the copy is left then,
  /// nor after any failure (or the error says where it is). Returns the
  /// pipes, sockets and devices inside that the copy passed over.
  @discardableResult
  func copyPackage(
    _ source: URL, to target: URL,
    progress: @escaping @Sendable (_ copied: Int64, _ total: Int64) -> Void
  ) throws -> [URL] {
    guard Self.involvesNetwork(source, target) else {
      return try copyPackageHere(source, to: target, progress: progress)
    }
    return try runAbandoningOnCancel { worker in
      try worker.copyPackageHere(source, to: target, progress: progress)
    }
  }

  /// One item of any kind, a folder with all it holds: staged beside `target`
  /// and refused when something stands there.
  func copyItem(_ source: URL, to target: URL) throws {
    var status = stat()
    guard lstat(source.path, &status) == 0 else { throw Self.posixError(errno, source) }
    if status.st_mode & S_IFMT == S_IFDIR {
      try copyPackage(source, to: target) { _, _ in }
    } else {
      try copy(source, to: target, size: Int64(status.st_size)) { _ in }
    }
  }

  private func copyPackageHere(
    _ source: URL, to target: URL,
    progress: @escaping @Sendable (_ copied: Int64, _ total: Int64) -> Void
  ) throws -> [URL] {
    let survey = try Self.survey(source, stop: stop)
    // A tree copy cannot go straight to the name (it would copy INTO an item
    // that appeared there), so a drop box gets the whole copy FileManager makes.
    guard !survey.needsPlainCopy, !Self.isWriteOnly(target.deletingLastPathComponent()) else {
      // The plain copy stops at such an entry and leaves half a package.
      if let special = try survey.firstSpecialFile ?? SpecialFile.first(in: [source]) {
        throw SpecialFile.NotCopied(name: special.lastPathComponent)
      }
      try FileManager.default.copyItem(at: source, to: target)
      return []
    }
    let staging = Self.stagingURL(beside: target)
    let note = StagingLedger.note(staging)
    defer { note.close() }
    let context = TreeCopyContext(interval: reportInterval, stop: stop) {
      progress($0, survey.bytes)
    }
    do {
      try runTreeCopy(source, to: staging, namedAs: target, context: context)
      try Self.renameIntoPlace(staging, target)
    } catch {
      guard Self.removeStaging(staging) else { throw Self.leftBehind(staging, after: error) }
      throw error
    }
    return context.passedOver
  }

  /// Errors name `target`, never the hidden staging name the user never saw.
  private func runTreeCopy(
    _ source: URL, to staging: URL, namedAs target: URL, context: TreeCopyContext
  ) throws {
    guard let state = copyfile_state_alloc() else { throw Self.posixError(ENOMEM, source) }
    defer { copyfile_state_free(state) }
    let callback: copyfile_callback_t = treeStatusCallback
    copyfile_state_set(
      state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
    let result = withExtendedLifetime(context) {
      copyfile_state_set(
        state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
      return copyfile(source.path, staging.path, state, Self.treeFlags(clones: clones))
    }
    let code = errno
    if context.cancelled { throw CancellationError() }
    if let failure = context.failure {
      throw Self.error(for: failure.code, source: failure.url, target: target)
    }
    // Failed before any entry: a missing source is the source's fault, the rest the target's.
    if result != 0 {
      throw Self.error(for: code, source: code == ENOENT ? source : target, target: target)
    }
  }

  /// The package's own data and every link, ACL, xattr and date inside it;
  /// links are copied as links, never followed out of the package, and holes
  /// in sparse files stay holes.
  private static func treeFlags(clones: Bool) -> copyfile_flags_t {
    let flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_DATA_SPARSE
    return copyfile_flags_t(clones ? flags | COPYFILE_CLONE : flags)
  }

  /// One lstat per entry, the package itself included. Read before copying:
  /// a walk of stats is cheap next to copying the bytes to another volume.
  static func survey(_ package: URL, stop: OneShotGate? = nil) throws -> PackageSurvey {
    var survey = PackageSurvey()
    survey.note(package)
    guard let walk = FileManager.default.enumerator(atPath: package.path) else { return survey }
    for case let relative as String in walk {
      if Task.isCancelled || stop?.isClaimed == true { throw CancellationError() }
      survey.note(package.appendingPathComponent(relative))
      if survey.needsPlainCopy { break }  // the total is not needed then
    }
    return survey
  }

  /// Beside the target, so the final rename stays on its volume; hidden and
  /// unique, so no listing shows it and nothing else can own that name. Short:
  /// a long package name plus a suffix could pass the 255-byte name limit.
  static func stagingURL(beside target: URL) -> URL {
    target.deletingLastPathComponent().appendingPathComponent(
      StagingLedger.stagingName(), isDirectory: true)
  }

  /// Fails with EEXIST when the target appeared after the scan: that item
  /// is someone else's and is left alone.
  static func renameIntoPlace(_ staging: URL, _ target: URL) throws {
    let code = placeExclusively(staging, at: target)
    guard code != 0 else { return }
    throw error(for: code, source: target, target: target)
  }

  /// `renamex_np(RENAME_EXCL)`, or 0 on success and the errno otherwise. A
  /// file system without the flag (some network shares) gets a check and a
  /// plain rename: a short window instead of no copy at all.
  static func placeExclusively(_ item: URL, at target: URL) -> Int32 {
    if renamex_np(item.path, target.path, UInt32(RENAME_EXCL)) == 0 { return 0 }
    let code = errno
    guard code == ENOTSUP || code == EINVAL else { return code }
    if FSIdentity.exists(target) { return EEXIST }
    return rename(item.path, target.path) == 0 ? 0 : errno
  }

  /// The staging tree is this copy's own by its unique name. False when part
  /// of it could not be removed.
  private static func removeStaging(_ staging: URL) -> Bool {
    guard FSIdentity.exists(staging) else { return true }
    do {
      try FileManager.default.removeItem(at: staging)
      return true
    } catch {
      return !FSIdentity.exists(staging)
    }
  }

  /// The copy's own failure, plus where the part that could not be removed is.
  private static func leftBehind(_ staging: URL, after error: Error) -> Error {
    let reason =
      error is CancellationError
      ? String(localized: "The copy was cancelled.") : (error as NSError).localizedDescription
    let message = String(
      localized: "\(reason) A partial copy could not be removed: \(staging.path)")
    return NSError(
      domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
      userInfo: [NSLocalizedDescriptionKey: message, NSUnderlyingErrorKey: error])
  }
}

extension FileCopier.PackageSurvey {
  /// Adds one entry: its size if it is a file, and whether it rules out the tree copy.
  fileprivate mutating func note(_ url: URL) {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { return }  // gone or unreadable: the copy says so
    let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
    let kind = status.st_mode & S_IFMT
    if status.st_flags & locked != 0
      || (kind == S_IFDIR && status.st_mode & S_IWUSR == 0)
    {
      needsPlainCopy = true
    }
    if kind == S_IFREG { bytes += Int64(status.st_size) }
    if firstSpecialFile == nil, SpecialFile.isSpecial(mode: status.st_mode) {
      firstSpecialFile = url
    }
  }
}

/// What the tree callback needs: bytes of the files finished so far, the
/// first failure, Cancel. Used only on the thread running `copyfile`.
private final class TreeCopyContext {
  struct Failure {
    let code: Int32
    let url: URL
  }

  let report: (Int64) -> Void
  let interval: Duration
  let stop: OneShotGate?
  var lastReport = ContinuousClock.now
  var finishedBytes: Int64 = 0
  var cancelled = false
  var failure: Failure?
  /// Pipes, sockets and devices: nothing of them can be read, so the walk
  /// goes past them and the caller reports each.
  var passedOver: [URL] = []

  init(interval: Duration, stop: OneShotGate?, report: @escaping (Int64) -> Void) {
    self.interval = interval
    self.stop = stop
    self.report = report
  }

  func handle(what: Int32, stage: Int32, state: copyfile_state_t?, source: String?) -> Int32 {
    if stage == COPYFILE_ERR {
      let path = source ?? ""
      failure = failure ?? Failure(code: errno, url: URL(fileURLWithPath: path))
      return COPYFILE_QUIT  // Skip would drop the file and still report success
    }
    if Task.isCancelled || stop?.isClaimed == true {
      cancelled = true
      return COPYFILE_QUIT
    }
    if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_START, let source,
      SpecialFile.isSpecial(URL(fileURLWithPath: source))
    {
      passedOver.append(URL(fileURLWithPath: source))
      return COPYFILE_SKIP
    }
    if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_FINISH {
      finishedBytes += copied(state)
      reportIfDue(finishedBytes)
    } else if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
      reportIfDue(finishedBytes + copied(state))
    }
    return COPYFILE_CONTINUE
  }

  private func copied(_ state: copyfile_state_t?) -> Int64 {
    var copied: off_t = 0
    return copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0
      ? Int64(copied) : 0
  }

  private func reportIfDue(_ bytes: Int64) {
    let now = ContinuousClock.now
    guard now - lastReport >= interval else { return }
    lastReport = now
    report(bytes)
  }
}

private func treeStatusCallback(
  what: Int32, stage: Int32, state: copyfile_state_t?, source: UnsafePointer<CChar>?,
  target: UnsafePointer<CChar>?, context: UnsafeMutableRawPointer?
) -> Int32 {
  guard let context else { return COPYFILE_QUIT }  // no context: no way to report a failure
  let path = source.map { String(cString: $0) }
  return Unmanaged<TreeCopyContext>.fromOpaque(context).takeUnretainedValue()
    .handle(what: what, stage: stage, state: state, source: path)
}
