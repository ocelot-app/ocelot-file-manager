import Foundation

/// The address of a location as text: what Copy Path gives and Properties
/// show. A path says where only on this Mac; on a server it means nothing
/// without the server, and a list such as Recents has no address at all.
enum LocationText {
  /// Nil for a place that is no folder anywhere.
  static func address(of url: URL) -> String? {
    if case .server(let scheme, let host)? = PlaceURL.place(of: url) {
      return "\(scheme)://\(host)"
    }
    if PlaceURL.isPlaceURL(url) { return nil }
    return RemoteURL.isRemote(url) ? url.absoluteString : url.path
  }
}
