import Foundation

extension UndoStack {
  /// Why one record could not be undone, and whether it stays on the stack.
  struct Failure {
    let reason: String
    /// The cause may pass (its disk is unplugged, its server does not
    /// answer): the record stays to be tried again. A refusal for good (the
    /// item is gone, another took its place, no permission) drops it, or it
    /// would fail on every press and block every step below it.
    let retry: Bool
  }

  /// The error of an attempt on `url`, which stays when the error may pass
  /// or the disk it is on is away.
  static func failure(_ error: Error, at url: URL) -> Failure {
    // Cancel in the status bar: what was not done yet stays to be undone.
    if error is CancellationError {
      return Failure(reason: String(localized: "The undo was cancelled."), retry: true)
    }
    return Failure(reason: reason(for: error), retry: isPassing(error) || isAway(url))
  }

  /// Why the entry at `url` is not the one an op left there, or nil. A
  /// remote record has no fingerprint; its server reports a missing item itself.
  static func refusal(_ fingerprint: FSIdentity.Fingerprint?, at url: URL) -> Failure? {
    guard let fingerprint else { return nil }
    guard FSIdentity.exists(url) else { return missing(url) }
    guard fingerprint.stillSameEntry(at: url) else {
      return Failure(
        reason: String(localized: "The item was changed or replaced since."), retry: false)
    }
    return nil
  }

  /// `work` on one item; when it fails, the step leaves the stack unless the
  /// cause may pass: one that stays blocks every step below it.
  static func orDropping(_ op: FileOp, at url: URL, _ work: () throws -> FileOp) throws -> FileOp {
    do {
      return try work()
    } catch {
      let failure = failure(error, at: url)
      throw UndoError.partial(
        inverse: nil, remaining: failure.retry ? op : nil, failed: url, reason: failure.reason)
    }
  }

  /// Nothing at `url`: gone for good, or on a disk that is not connected now.
  static func missing(_ url: URL) -> Failure {
    guard isAway(url) else {
      return Failure(reason: String(localized: "The item no longer exists."), retry: false)
    }
    return Failure(reason: String(localized: "The disk it is on is not connected."), retry: true)
  }

  static func reason(for error: Error) -> String {
    if let fileError = error as? FileOperationError { return FileOperations.reason(for: fileError) }
    return (error as NSError).localizedDescription
  }

  /// Errors a later try may not meet: a server that did not answer or could
  /// not be reached, a disk that went away mid-call, an item in use.
  static func isPassing(_ error: Error) -> Bool {
    if case FileSystemError.timedOut = error { return true }
    if let urlError = error as? URLError { return passingURLCodes.contains(urlError.code) }
    var current: NSError? = error as NSError
    while let nsError = current {
      if nsError.domain == NSPOSIXErrorDomain, passingPOSIXCodes.contains(Int32(nsError.code)) {
        return true
      }
      current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }

  private static let passingURLCodes: Set<URLError.Code> = [
    .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
    .dnsLookupFailed, .notConnectedToInternet,
  ]

  private static let passingPOSIXCodes: Set<Int32> = [
    ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ENETRESET, ECONNRESET,
    ECONNREFUSED, ENOTCONN, ENXIO, ENODEV, EBUSY, EAGAIN, EINTR,
  ]

  /// True when `url` is on a disk under /Volumes that is not mounted now: its
  /// mount point is missing, or is a plain folder left on the startup disk.
  /// The startup disk's own entry there is a link to "/", always present.
  static func isAway(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
    guard parts.count >= 2, parts[0] == "Volumes" else { return false }
    var mount = stat()
    var volumes = stat()
    guard lstat("/Volumes/\(parts[1])", &mount) == 0 else { return true }
    guard mount.st_mode & S_IFMT == S_IFDIR, lstat("/Volumes", &volumes) == 0 else {
      return false
    }
    return mount.st_dev == volumes.st_dev
  }
}
