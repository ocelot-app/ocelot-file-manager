import Foundation
import NetFS

/// Connect to Server through NetFS (the system's own mounter): SMB, AFP, NFS, FTP, WebDAV.
/// The system shows its own credentials UI when needed. Never blocks: async
/// completion on the main queue with the mount points.
@MainActor
enum NetworkMountService {
  enum MountError: Error, LocalizedError, Equatable {
    case invalidAddress
    case failed(status: Int32)
    /// The user closed the system's sheet: nothing to report.
    case cancelled
    /// The same address is being connected already.
    case alreadyConnecting
    /// The server never answered; the attempt was cancelled.
    case timedOut
    var errorDescription: String? {
      switch self {
      case .invalidAddress:
        return String(
          localized: "Enter a server address such as smb://server/share or https://host/dav.")
      case .failed(let status):
        return NetworkStatus.message(for: status)
      case .timedOut:
        return String(localized: "The server did not answer in time.")
      case .cancelled, .alreadyConnecting:
        return nil
      }
    }

    /// Worth an alert: a closed sheet or a second click on a server is not.
    var isReportable: Bool { self != .cancelled && self != .alreadyConnecting }
  }

  /// Addresses being mounted now: a second request for one of them would open
  /// a second system sheet, and the two attempts break each other's session.
  private static var connecting: Set<String> = []
  /// Longer than any live server takes; a dead one is cancelled here, so its
  /// address does not stay "connecting" for the rest of the run.
  static let mountTimeout: Duration = .seconds(60)

  nonisolated static let supportedSchemes: Set<String> = [
    "smb", "cifs", "afp", "nfs", "ftp", "http", "https", "webdav", "webdavs",
  ]

  /// What Connect to Server does with an address: mount it, or hand a
  /// `vnc://` address to the system's Screen Sharing (never to NetFS).
  enum Route: Equatable {
    case mount(URL)
    case shareScreen(URL)
  }

  /// Normalizes user text: adds smb:// when no scheme is given; validates the scheme.
  nonisolated static func url(fromTyped text: String) -> URL? {
    var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if !trimmed.contains("://") { trimmed = "smb://" + trimmed }
    guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
      supportedSchemes.contains(scheme) || scheme == ScreenSharing.scheme, url.host != nil
    else { return nil }
    return url
  }

  nonisolated static func route(fromTyped text: String) -> Route? {
    guard let url = url(fromTyped: text) else { return nil }
    return ScreenSharing.isScreenSharing(url) ? .shareScreen(url) : .mount(url)
  }

  /// Mounts `url`; `signIn` is what listing the server's shares used, so the
  /// mount asks nothing again (automatic: the system decides, sheet included).
  static func mount(
    _ url: URL, signIn: NetworkSignIn = .automatic,
    completion: @escaping @MainActor (Result<[URL], MountError>) -> Void
  ) {
    guard let scheme = url.scheme?.lowercased(), supportedSchemes.contains(scheme) else {
      Task { @MainActor in completion(.failure(.invalidAddress)) }
      return
    }
    let key = strippingCredentials(url).absoluteString.lowercased()
    attempt(key: key, timeout: mountTimeout, completion: completion) { finish in
      startSystemMount(url, signIn: signIn, finish: finish)
    }
  }

  /// One attempt per address at a time, one answer, a deadline. `start`
  /// begins the work, reports through `finish` and returns how to cancel it
  /// (nil when it already finished). A second attempt for `key` meanwhile is
  /// refused; the address is free again once the answer is in.
  static func attempt(
    key: String, timeout: Duration,
    completion: @escaping @MainActor (Result<[URL], MountError>) -> Void,
    start: (_ finish: @escaping @MainActor (Result<[URL], MountError>) -> Void) -> (() -> Void)?
  ) {
    guard connecting.insert(key).inserted else {
      Task { @MainActor in completion(.failure(.alreadyConnecting)) }
      return
    }
    // One finish only: the report block, the early status and the deadline each race for it.
    let gate = OneShotGate()
    let finish: @MainActor (Result<[URL], MountError>) -> Void = { result in
      guard gate.claim() else { return }
      connecting.remove(key)
      completion(result)
    }
    guard let cancel = start(finish) else { return }
    Task { @MainActor in
      try? await Task.sleep(for: timeout)
      guard gate.claim() else { return }
      cancel()
      connecting.remove(key)
      completion(.failure(.timedOut))
    }
  }

  /// The system's mount: NetFS asks for what it still needs (sheet included).
  private static func startSystemMount(
    _ url: URL, signIn: NetworkSignIn,
    finish: @escaping @MainActor (Result<[URL], MountError>) -> Void
  ) -> (() -> Void)? {
    var user: CFString?
    var password: CFString?
    var openOptions: [String: Any] = [:]
    switch signIn {
    case .automatic: break
    case .guest: openOptions[NetFSShareLister.Keys.useGuest] = true
    case .user(let name, let secret):
      user = name as CFString
      password = secret as CFString
    }
    let options: CFMutableDictionary? =
      openOptions.isEmpty
      ? nil : (NSMutableDictionary(dictionary: openOptions) as CFMutableDictionary)
    let report: NetFSMountURLBlock = { status, _, mountpoints in
      let urls =
        (mountpoints as? [String])?.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? []
      Task { @MainActor in finish(Self.result(status: status, mountpoints: urls)) }
    }
    var requestID: AsyncRequestID?
    let status = NetFSMountURLAsync(
      url as CFURL, nil, user, password, options, nil, &requestID, DispatchQueue.main, report)
    if status != 0 {
      Task { @MainActor in finish(Self.result(status: status, mountpoints: [])) }
      return nil
    }
    let request = requestID
    return { NetFSMountURLCancel(request) }
  }

  static func result(status: Int32, mountpoints: [URL]) -> Result<[URL], MountError> {
    if status == 0 { return .success(mountpoints) }
    if NetworkStatus.isCancelled(status) { return .failure(.cancelled) }
    return .failure(.failed(status: status))
  }

  /// A mount as one awaitable step.
  static func mount(_ url: URL, signIn: NetworkSignIn) async -> Result<[URL], MountError> {
    await withCheckedContinuation { continuation in
      mount(url, signIn: signIn) { continuation.resume(returning: $0) }
    }
  }

  // MARK: Recent servers (UserDefaults)

  nonisolated private static let recentKey = "recentServers"
  nonisolated static var recentServers: [String] {
    UserDefaults.standard.stringArray(forKey: recentKey) ?? []
  }
  nonisolated static let recentLimit = 10

  /// Stored without user name and password: UserDefaults is plain text, and the
  /// system keychain already remembers credentials the user chose to save.
  nonisolated static func remember(_ url: URL) {
    let address = Self.strippingCredentials(url).absoluteString
    var list = recentServers.filter { $0 != address }
    list.insert(address, at: 0)
    UserDefaults.standard.set(Array(list.prefix(recentLimit)), forKey: recentKey)
  }

  nonisolated static func strippingCredentials(_ url: URL) -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url
    }
    components.user = nil
    components.password = nil
    return components.url ?? url
  }
  nonisolated static func forget(_ address: String) {
    UserDefaults.standard.set(recentServers.filter { $0 != address }, forKey: recentKey)
  }
}
