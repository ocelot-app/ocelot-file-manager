import Foundation

/// How a folder on a network volume or a server is kept fresh. smbfs turns a kqueue watch into an SMB
/// CHANGE_NOTIFY on the server, so SMB folders get events plus a slow safety
/// check; NFS, WebDAV, AFP and the built-in server clients have no
/// notifications and are checked. A check is cheap — one stat of the folder,
/// or its ETag on a WebDAV server — and the listing is read only when that
/// stamp changed, or once `fullListingAfter` has passed (writing into an
/// existing file does not change its folder's date).
public struct NetworkWatchPolicy: Equatable, Sendable {
  public let usesNotifications: Bool
  public let fullListingAfter: Duration

  public init(usesNotifications: Bool, fullListingAfter: Duration) {
    self.usesNotifications = usesNotifications
    self.fullListingAfter = fullListingAfter
  }

  /// With events arriving, a full listing every five minutes catches what
  /// they cannot report (a file growing in place).
  public static let smbFullListingAfter: Duration = .seconds(300)
  /// Without events, sizes and dates of the files inside stay within half a minute.
  public static let pollFullListingAfter: Duration = .seconds(30)

  public static func `for`(fileSystemType type: String?) -> NetworkWatchPolicy {
    switch type?.lowercased() {
    case "smbfs":
      return NetworkWatchPolicy(usesNotifications: true, fullListingAfter: smbFullListingAfter)
    default:
      return NetworkWatchPolicy(usesNotifications: false, fullListingAfter: pollFullListingAfter)
    }
  }

  /// Whether a check calls for a listing. `stamp` nil = the cheap check
  /// failed or the location has none (the listing then tells); `previous`
  /// nil = nothing to compare yet; `sinceListing` = since the last listing.
  public func needsListing(stamp: String?, previous: String?, sinceListing: Duration?) -> Bool {
    guard let stamp, let previous, let sinceListing else { return true }
    return stamp != previous || sinceListing >= fullListingAfter
  }
}

/// How often folders are checked. The folder the user is looking at — the
/// active pane of the key window — is checked often, since a check costs one
/// tiny request; others keep the regular interval; a folder whose server
/// sends events needs only the safety check.
public struct NetworkCheckTiming: Equatable, Sendable {
  public var focused: Duration
  public var unfocused: Duration
  public var safety: Duration

  public init(focused: Duration, unfocused: Duration, safety: Duration) {
    self.focused = focused
    self.unfocused = unfocused
    self.safety = safety
  }

  public static let standard = NetworkCheckTiming(
    focused: .seconds(1), unfocused: .seconds(4), safety: .seconds(30))

  /// `watching`: events arrive for the folder. `cheapStamp`: a check is one
  /// small request; without one every check is a full listing, so it is not
  /// sped up for focus.
  public func interval(focused isFocused: Bool, watching: Bool, cheapStamp: Bool) -> Duration {
    if watching { return safety }
    return isFocused && cheapStamp ? focused : unfocused
  }
}

/// Opening a watch descriptor on a share is a request to the server; a dead
/// server blocks the call. The open runs on NetworkIO-style disposable
/// threads with a deadline; a descriptor that arrives after the deadline is
/// closed at once instead of leaking.
public enum NetworkWatchOpener {
  /// Long enough for a slow VPN, short enough that the pane falls back to
  /// checks before anyone notices.
  public static let timeout: Duration = .seconds(2)

  private static let queue = DispatchQueue(
    label: "dev.ocelot.network-watch-open", qos: .utility, attributes: .concurrent)

  /// The descriptor, or nil on failure or timeout. `open` is injectable for tests.
  public static func open(
    _ path: String, timeout: Duration = NetworkWatchOpener.timeout,
    using open: @escaping @Sendable (String) -> Int32 = { Darwin.open($0, O_EVTONLY) }
  ) async -> Int32? {
    let gate = OneShotGate()
    return await withCheckedContinuation { continuation in
      queue.async {
        let fd = open(path)
        if gate.claim() {
          continuation.resume(returning: fd >= 0 ? fd : nil)
        } else if fd >= 0 {
          close(fd)  // the caller gave up on it
        }
      }
      queue.asyncAfter(deadline: .now() + timeout.timeInterval) {
        if gate.claim() { continuation.resume(returning: nil) }
      }
    }
  }

  /// The folder's modification time (to the nanosecond, as text), read with
  /// a fresh stat (no URL cache), bounded like a listing stat. Nil when the
  /// folder cannot be stat'ed in time.
  public static func folderStamp(_ url: URL, timeout: Duration = NetworkIO.statTimeout) async
    -> String?
  {
    // Resolving a link is a stat on the share as well: inside the deadline.
    return try? await NetworkIO.run(timeout: timeout, path: url.path) { () -> String? in
      let path = DirectoryLoader.enumerable(url).path
      var info = stat()
      guard stat(path, &info) == 0 else { return nil }
      return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    } ?? nil
  }
}
