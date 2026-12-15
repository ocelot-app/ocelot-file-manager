import AppKit

/// Opens another Mac's screen in the system's Screen Sharing app, which asks
/// for the account itself: Ocelot never sees the password.
@MainActor
enum ScreenSharingService {
  @discardableResult
  static func open(_ url: URL) -> Bool {
    guard ScreenSharing.isScreenSharing(url) else { return false }
    return NSWorkspace.shared.open(url)
  }

  /// A Mac found on the local network: its announced name is resolved to a host first.
  static func open(bonjourName name: String) async -> Bool {
    guard let host = await host(ofScreen: name), let url = ScreenSharing.url(host: host) else {
      return false
    }
    return open(url)
  }

  typealias Resolve = @MainActor (_ name: String, _ type: String) async -> String?

  /// The host behind a Mac's announced name: its screen-sharing service,
  /// else its file service. One Mac announces both under one name and host,
  /// and the system may refuse Ocelot the screen-sharing type alone.
  static func host(
    ofScreen name: String,
    resolve: Resolve = { await BonjourResolver.hostName(service: $0, type: $1) }
  ) async -> String? {
    for type in [ScreenSharing.bonjourType, BonjourBrowser.smbType, BonjourBrowser.afpType] {
      if let host = await resolve(name, type) { return host }
    }
    return nil
  }

  static func failure(host: String) -> String {
    String(
      localized:
        "Can’t share the screen of “\(NameDirection.isolated(host))”: it is not reachable on the network."
    )
  }
}
