import Foundation

/// A file server as a place (Network ▸ a Mac, or `smb://host` typed in
/// Connect to Server): its shared folders listed in the pane, a share
/// mounted when it is opened, the sign-in asked in the pane itself.
extension PaneModel {
  /// The place that lists the shares of `url`'s server, when it is an SMB or
  /// AFP address without a share (`smb://host` or `smb://host/`).
  static func serverPlace(for url: URL) -> URL? {
    guard let scheme = url.scheme?.lowercased(), NetworkServer.listedSchemes.contains(scheme),
      let host = url.host(percentEncoded: false), !host.isEmpty,
      url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .isEmpty
    else { return nil }
    return PlaceURL.url(for: .server(scheme: scheme, host: host))
  }

  /// The server this pane lists, if it lists one.
  var listedServer: (scheme: String, host: String)? {
    guard case .server(let scheme, let host)? = PlaceURL.place(of: currentURL) else { return nil }
    return (scheme, host)
  }

  var isNetworkServerView: Bool { listedServer != nil }

  /// Takes the connection the last listing noted; the sign-ins are not
  /// observed, so a view reading them directly would keep a stale line.
  func refreshNetworkConnection() {
    let now = listedServer.flatMap { networkSignIns.connection(scheme: $0.scheme, host: $0.host) }
    if now != networkConnection { networkConnection = now }
  }

  /// Opening a share that is not mounted: mount it with the sign-in that
  /// listed it, then show it. False when `item` is not such a share.
  func openNetworkShare(_ item: FileItem) -> Bool {
    guard let server = listedServer, !item.url.isFileURL,
      item.url.scheme?.lowercased() == server.scheme
    else { return false }
    let share = item.url
    let signIns = networkSignIns
    Task {
      // The remembered sign-in comes from the Keychain, which may block on a
      // prompt: never read on the main actor.
      let signIn = await Task.detached(priority: .userInitiated) {
        signIns.signIn(scheme: server.scheme, host: server.host)
      }.value
      switch await shareMounter(share, signIn) {
      case .success(let mountpoints):
        MountTable.shared.refresh()
        NotificationCenter.default.post(name: AppLifecycle.volumesDidChange, object: nil)
        if let first = mountpoints.first { navigate(to: first) } else { reload() }
      case .failure(let failure):
        if failure.isReportable { alertMessage = failure.localizedDescription }
      }
    }
    return true
  }

  /// The sign-in form's Connect: remembered for this run (and in the Keychain
  /// when asked), then the shares are listed again.
  func signIn(name: String, password: String, remember: Bool) {
    guard let server = listedServer else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    networkSignIns.set(
      .user(name: trimmed, password: password), scheme: server.scheme, host: server.host,
      remember: remember
    ) { [weak self] error in
      Task { @MainActor [weak self] in
        self?.alertMessage = String(
          localized: "The sign-in could not be remembered: \(ErrorText.message(for: error))")
      }
    }
    networkSignInShown = false
    reload()
  }

  /// A Mac that takes the Apple Account lets it in only through the system's
  /// own window, where the shares to connect are chosen. Once one is mounted
  /// the server's shares can be listed, so the view lists them again.
  func signInWithAppleAccount() {
    guard let server = listedServer,
      let url = NetworkServer.serverURL(scheme: server.scheme, host: server.host)
    else { return }
    networkSignInShown = false
    Task {
      switch await shareMounter(url, .automatic) {
      case .success:
        MountTable.shared.refresh()
        NotificationCenter.default.post(name: AppLifecycle.volumesDidChange, object: nil)
        reload()
      case .failure(let failure):
        if failure.isReportable { alertMessage = failure.localizedDescription }
      }
    }
  }

  /// The listed computer's screen in the system's Screen Sharing app: a Mac
  /// found nearby by its announced name, any other server by its address.
  /// Screen Sharing itself says so when the computer does not share it.
  func shareServerScreen() {
    guard let server = listedServer,
      let url = NetworkServer.serverURL(scheme: server.scheme, host: server.host)
    else { return }
    let host = server.host
    Task {
      let opened: Bool
      if let name = ScreenSharing.bonjourName(inServerURL: url) {
        opened = await ScreenSharingService.open(bonjourName: name)
      } else if let screen = ScreenSharing.url(host: host) {
        opened = ScreenSharingService.open(screen)
      } else {
        opened = false
      }
      if !opened {
        alertMessage = ScreenSharingService.failure(host: NetworkServer.displayName(ofHost: host))
      }
    }
  }

  func signInAsGuest() {
    guard let server = listedServer else { return }
    networkSignIns.set(.guest, scheme: server.scheme, host: server.host, remember: false)
    networkSignInShown = false
    reload()
  }
}
