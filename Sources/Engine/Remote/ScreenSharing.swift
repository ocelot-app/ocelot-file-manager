import Foundation

/// Addresses for the system's Screen Sharing app. Ocelot only
/// builds the `vnc://` address; the system app asks for the account and
/// shows the desktop.
enum ScreenSharing {
  static let scheme = "vnc"
  /// The Bonjour service a Mac announces while Screen Sharing or Remote Management is on.
  static let bonjourType = "_rfb._tcp"
  /// The file-sharing services whose names appear inside a mounted share's address.
  static let fileServiceSuffixes = [
    "._smb._tcp.local", "._afpovertcp._tcp.local", "._nfs._tcp.local",
  ]

  /// `vnc://Studio.local` for a host name that Bonjour resolved (its
  /// trailing root dot dropped); nil for an empty name.
  static func url(host: String) -> URL? {
    var name = host.trimmingCharacters(in: .whitespaces)
    if name.hasSuffix(".") { name.removeLast() }
    guard !name.isEmpty,
      let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
    else { return nil }
    return URL(string: "\(scheme)://\(encoded)")
  }

  static func isScreenSharing(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme }

  /// The Bonjour name of the Mac behind a mounted share, when the share was
  /// mounted by that name (`smb://me@Studio._smb._tcp.local/Public` →
  /// "Studio"), as Ocelot's Nearby list does.
  /// A share mounted by host name or address gives nil.
  static func bonjourName(inServerURL url: URL) -> String? {
    guard var host = url.host(percentEncoded: false) else { return nil }
    if host.hasSuffix(".") { host.removeLast() }
    for suffix in fileServiceSuffixes where host.lowercased().hasSuffix(suffix) {
      let name = String(host.dropLast(suffix.count))
      return name.isEmpty ? nil : name
    }
    return nil
  }
}
